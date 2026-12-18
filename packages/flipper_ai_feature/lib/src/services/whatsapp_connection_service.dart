import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/whatsapp_branch.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart'
    show resolveWhatsAppPhoneNumberId;
import 'package:flipper_services/whatsapp_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:brick_offline_first/brick_offline_first.dart';

const Object _unset = Object();

/// State representing WhatsApp connection status
class WhatsAppConnectionState {
  final bool isConnected;
  final String? phoneNumberId;
  final bool isLoading;
  final String? error;

  /// The branch this state was read for. Replies and the inbox use it, so a
  /// branch switch never sends through another branch's number.
  final String branchId;

  /// Connected the old way: a business-wide Phone Number ID on the shared
  /// Yegobox app, not this branch's own number. The connector serves that
  /// inbox only to the branch it is assigned to, and sends from the shared
  /// number (no `X-WhatsApp-Number` header).
  final bool legacy;

  /// Why the state could not be read, when it could not.
  final Object? failure;

  const WhatsAppConnectionState({
    this.isConnected = false,
    this.phoneNumberId,
    this.isLoading = false,
    this.error,
    this.branchId = '',
    this.legacy = false,
    this.failure,
  });

  /// The `X-WhatsApp-Number` to send with: none for a legacy connection.
  String? get senderPhone => legacy ? null : phoneNumberId;

  WhatsAppConnectionState copyWith({
    bool? isConnected,
    Object? phoneNumberId = _unset,
    bool? isLoading,
    Object? error = _unset,
  }) {
    return WhatsAppConnectionState(
      isConnected: isConnected ?? this.isConnected,
      phoneNumberId: identical(phoneNumberId, _unset)
          ? this.phoneNumberId
          : phoneNumberId as String?,
      isLoading: isLoading ?? this.isLoading,
      error: identical(error, _unset) ? this.error : error as String?,
      branchId: branchId,
      legacy: legacy,
      failure: failure,
    );
  }
}

/// Service for managing WhatsApp connection business logic.
///
/// Source of truth is [Business.messagingChannels] on Supabase.
/// Local Brick + prefs mirror it for offline / this device.
class WhatsAppConnectionService {
  final WhatsAppService _whatsappService;
  final Repository _repository;

  final Future<WhatsAppBranchClient> Function(String branchId) _openClient;
  final Future<String?> Function() _legacyPhone;

  WhatsAppConnectionService({
    WhatsAppService? whatsappService,
    Repository? repository,
    Future<WhatsAppBranchClient> Function(String branchId)? openClient,
    Future<String?> Function()? legacyPhone,
  })  : _whatsappService = whatsappService ?? WhatsAppService(),
        _repository = repository ?? Repository(),
        _openClient =
            openClient ?? ((branchId) => whatsappBranch(branchId: branchId)),
        _legacyPhone = legacyPhone ?? resolveWhatsAppPhoneNumberId;

  Future<Business?> _currentBusiness({bool hydrateRemote = false}) async {
    final businessId = ProxyService.box.getBusinessId();
    if (businessId == null || businessId.isEmpty) return null;

    final query = Query(where: [Where('id').isExactly(businessId)]);
    final result = await _repository.get<Business>(
      query: query,
      policy: hydrateRemote
          ? OfflineFirstGetPolicy.alwaysHydrate
          : OfflineFirstGetPolicy.localOnly,
    );
    return result.firstOrNull;
  }

  /// The branch's own number when the connector has one, else the Phone
  /// Number ID a shop saved the old way (see [WhatsAppConnectionState.legacy]),
  /// so shops connected before branch setup keep their inbox. Never throws:
  /// Local mode, no branch or an unreachable connector come back as
  /// [WhatsAppConnectionState.failure].
  Future<WhatsAppConnectionState> getConnectionState({
    String branchId = '',
  }) async {
    Object? failure;
    WhatsAppBranchClient? client;
    try {
      client = await _openClient(branchId);
      final status = await client.status();
      final phone = status['phone_number_id'];
      if (status['connected'] == true && phone is String && phone.isNotEmpty) {
        return WhatsAppConnectionState(
          isConnected: true,
          phoneNumberId: phone,
          branchId: branchId,
        );
      }
    } catch (e) {
      failure = e;
      // Local mode has no connector to reach, so no inbox either.
      if (e is WhatsAppSetupError &&
          e.code == WhatsAppSetupErrorCode.needsCloud) {
        return WhatsAppConnectionState(
          branchId: branchId,
          failure: e,
          error: e.toString(),
        );
      }
    } finally {
      client?.close();
    }
    final legacy = await _readLegacyPhone();
    if (legacy != null) {
      return WhatsAppConnectionState(
        isConnected: true,
        phoneNumberId: legacy,
        branchId: branchId,
        legacy: true,
      );
    }
    return WhatsAppConnectionState(
      branchId: branchId,
      failure: failure,
      error: failure?.toString(),
    );
  }

  /// Local reads only, bounded so the Flo header never waits on it.
  Future<String?> _readLegacyPhone() async {
    try {
      final phone = await _legacyPhone().timeout(const Duration(seconds: 5));
      return phone == null || phone.isEmpty ? null : phone;
    } catch (_) {
      return null;
    }
  }

  Future<WhatsAppConnectionState> connect(String phoneNumberId) async {
    if (phoneNumberId.isEmpty) {
      return WhatsAppConnectionState(
        isConnected: false,
        error: FlipperL10n.current.aiWhatsappPhoneIdEmpty,
      );
    }

    try {
      final isValid = await _whatsappService.validatePhoneNumberId(
        phoneNumberId,
      );

      if (!isValid) {
        return WhatsAppConnectionState(
          isConnected: false,
          error: FlipperL10n.current.aiWhatsappPhoneIdInvalid,
        );
      }

      await _updateBusinessMessagingChannels(phoneNumberId);

      await ProxyService.box.writeString(
        key: 'whatsAppPhoneNumberId',
        value: phoneNumberId,
      );

      return WhatsAppConnectionState(
        isConnected: true,
        phoneNumberId: phoneNumberId,
      );
    } catch (e) {
      await ProxyService.box.writeString(
        key: 'whatsAppPhoneNumberId',
        value: '',
      );

      return WhatsAppConnectionState(
        isConnected: false,
        error: e.toString().replaceAll('Exception: ', ''),
      );
    }
  }

  Future<WhatsAppConnectionState> disconnect() async {
    try {
      await _updateBusinessMessagingChannels(null);

      await ProxyService.box.writeString(
        key: 'whatsAppPhoneNumberId',
        value: '',
      );

      return const WhatsAppConnectionState(isConnected: false);
    } catch (e) {
      return WhatsAppConnectionState(
        isConnected: false,
        error: e.toString().replaceAll('Exception: ', ''),
      );
    }
  }

  /// Persist Phone Number ID on Business locally and on Supabase.
  Future<void> _updateBusinessMessagingChannels(String? phoneNumberId) async {
    final businessId = ProxyService.box.getBusinessId();
    if (businessId == null || businessId.isEmpty) {
      throw Exception(FlipperL10n.current.aiWhatsappNoBusiness);
    }

    final business = await _currentBusiness(hydrateRemote: false);
    if (business == null) {
      throw Exception(FlipperL10n.current.aiWhatsappBusinessNotFound);
    }

    // Mutate in place (avoids broken Business.copyWith field drops).
    business.setWhatsAppPhoneNumberId(phoneNumberId);
    final channels = business.messagingChannelsMap();

    // Direct jsonb write — Brick serializes messaging_channels as a JSON string,
    // which PostgREST can reject / store incorrectly for jsonb columns.
    await Supabase.instance.client
        .from('businesses')
        .update({'messaging_channels': channels}).eq('id', businessId);

    // Keep local Brick / Turso in sync for offline reads.
    await _repository.upsert<Business>(
      business,
      policy: OfflineFirstUpsertPolicy.localOnly,
    );
  }
}
