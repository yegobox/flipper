import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/interfaces/ebm_interface.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/ebm_helper.dart';
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// Branches whose EBM Ditto subscription has already been registered this
/// session. `ebm()` is called many times per bulk import; without this guard
/// every call for an EBM-less (offline / non-VAT) customer re-registers the
/// same subscription and blocks 500ms, leaking subscriptions until the Ditto
/// sync engine stalls (observed as the import freezing mid-batch).
final Set<String> _ebmSubscribedBranches = <String>{};

mixin EbmMixin implements EbmInterface {
  DittoService get dittoService => DittoService.instance;
  Repository get repository;

  @override
  Future<bool> saveEbm({
    required String branchId,
    required String severUrl,
    required String mrc,
    required String bhFId,
    bool vatEnabled = false,
    bool tourismTaxEnabled = false,
    String? dataConnectorUrl,
  }) async {
    try {
      final business = await ProxyService.legacyStrategy.getBusiness(
        businessId: ProxyService.box.getBusinessId()!,
      );

      if (business == null) {
        throw Exception("Business not found");
      }

      final query = Query(
        where: [
          Where('branchId').isExactly(branchId),
          Where('bhfId').isExactly(bhFId),
        ],
      );

      final ebm = await repository.get<Ebm>(
        query: query,
        policy: OfflineFirstGetPolicy.awaitRemoteWhenNoneExist,
      );

      final existingEbm = ebm.firstOrNull;

      final resolvedTin = (await effectiveTin(
        business: business,
        branchId: branchId,
      ));

      // Check if resolvedTin is null to avoid runtime exception
      if (resolvedTin == null) {
        throw Exception(
          "Could not resolve TIN number for EBM creation. Business or branch may not have a valid TIN.",
        );
      }

      Ebm updatedEbm =
          existingEbm ??
          Ebm(
            mrc: mrc,
            bhfId: bhFId,
            tinNumber: resolvedTin,
            dvcSrlNo: business.dvcSrlNo ?? "vsdcyegoboxltd",
            userId: ProxyService.box.getUserId()!,
            taxServerUrl: severUrl,
            businessId: business.id,
            branchId: branchId,
            vatEnabled: vatEnabled,
            tourismTaxEnabled: tourismTaxEnabled,
            dataConnectorUrl: dataConnectorUrl,
          );

      if (existingEbm != null) {
        updatedEbm.taxServerUrl = severUrl;
        updatedEbm.vatEnabled = vatEnabled;
        updatedEbm.tourismTaxEnabled = tourismTaxEnabled;
        updatedEbm.mrc = mrc;
        updatedEbm.dataConnectorUrl = dataConnectorUrl;
      } else if (dataConnectorUrl != null) {
        updatedEbm.dataConnectorUrl = dataConnectorUrl;
      }

      await repository.upsert(updatedEbm);

      final supabase = Supabase.instance.client;
      await supabase.from('ebms').upsert({
        'id': updatedEbm.id,
        'bhf_id': updatedEbm.bhfId,
        'tin_number': updatedEbm.tinNumber,
        'dvc_srl_no': updatedEbm.dvcSrlNo,
        'user_id': updatedEbm.userId,
        'tax_server_url': updatedEbm.taxServerUrl,
        'business_id': updatedEbm.businessId,
        'branch_id': updatedEbm.branchId,
        'vat_enabled': updatedEbm.vatEnabled,
        'tourism_tax_enabled': updatedEbm.tourismTaxEnabled,
        'mrc': updatedEbm.mrc,
        'data_connector_url': updatedEbm.dataConnectorUrl,
      });
      return true;
    } catch (e) {
      talker.error('Error saving EBM: $e');
      return false;
    }
  }

  @override
  Future<Ebm?> ebm({required String branchId, bool fetchRemote = true}) async {
    try {
      // First try to get from local repository with offline-first approach
      final query = Query(where: [Where('branchId').isExactly(branchId)]);

      // Select policy based on fetchRemote parameter
      final policy = fetchRemote
          ? OfflineFirstGetPolicy.alwaysHydrate
          : OfflineFirstGetPolicy.localOnly;

      List<Ebm> fetchedEbms = await repository.get<Ebm>(
        query: query,
        policy: policy,
      );

      // If no data found locally and fetchRemote is true, try Ditto direct query
      if (fetchedEbms.isEmpty && fetchRemote) {
        final ditto = dittoService.dittoInstance;
        if (ditto != null) {
          const dittoQuery = 'SELECT * FROM ebms WHERE branchId = :branchId';
          final arguments = {'branchId': branchId};

          // Register the subscription only once per branch. Re-registering the
          // identical subscription on every call leaks subscriptions and, in
          // bulk imports (many ebm() calls), eventually stalls Ditto sync.
          final firstSubscription = _ebmSubscribedBranches.add(branchId);
          if (firstSubscription) {
            final preparedEbmFetch = prepareDqlSyncSubscription(
              dittoQuery,
              arguments,
            );
            SharedSyncSubscriptions.register(
              ditto,
              preparedEbmFetch.dql,
              arguments: preparedEbmFetch.arguments,
            );
            // Give the initial subscription a moment to sync. Subsequent calls
            // reuse the live subscription and must not pay this 500ms again.
            await Future.delayed(const Duration(milliseconds: 500));
          }

          // Execute query directly
          final result = await ditto.store.execute(
            dittoQuery,
            arguments: arguments,
          );
          final items = result.items.toList();

          if (items.isNotEmpty) {
            // Parse first result and save to local repository for future offline access
            final ebmData = items.first.value;
            final ebm = Ebm(
              id: ebmData['id'] as String? ?? ebmData['_id'] as String?,
              mrc: ebmData['mrc'] as String? ?? '',
              bhfId:
                  ebmData['bhfId'] as String? ??
                  ebmData['bhf_id'] as String? ??
                  '',
              tinNumber:
                  ebmData['tinNumber'] as int? ??
                  ebmData['tin_number'] as int? ??
                  0,
              dvcSrlNo:
                  ebmData['dvcSrlNo'] as String? ??
                  ebmData['dvc_srl_no'] as String? ??
                  "",
              userId:
                  ebmData['userId'] as String? ??
                  ebmData['user_id'] as String? ??
                  ProxyService.box.getUserId() ??
                  "",
              taxServerUrl:
                  ebmData['taxServerUrl'] as String? ??
                  ebmData['tax_server_url'] as String? ??
                  '',
              businessId:
                  ebmData['businessId'] as String? ??
                  ebmData['business_id'] as String? ??
                  ProxyService.box.getBusinessId() ??
                  "",
              branchId:
                  ebmData['branchId'] as String? ??
                  ebmData['branch_id'] as String? ??
                  branchId,
              vatEnabled:
                  ebmData['vatEnabled'] as bool? ??
                  ebmData['vat_enabled'] as bool?,
              ebmEnabled:
                  ebmData['ebmEnabled'] as bool? ??
                  ebmData['ebm_enabled'] as bool?,
              purchaseCodeRequired:
                  ebmData['purchaseCodeRequired'] as bool? ??
                  ebmData['purchase_code_required'] as bool?,
              remoteServerUrl:
                  ebmData['remoteServerUrl'] as String? ??
                  ebmData['remote_server_url'] as String?,
              dataConnectorUrl:
                  ebmData['dataConnectorUrl'] as String? ??
                  ebmData['data_connector_url'] as String?,
            );

            // Save to local repository to ensure offline availability
            await repository.upsert<Ebm>(ebm);
            return ebm;
          }
        }
      }

      // Return the first EBM from local repository if found
      return fetchedEbms.isNotEmpty ? fetchedEbms[0] : null;
    } catch (e, st) {
      talker.error('Error fetching EBM: $e\n$st');
      return null;
    }
  }

  @override
  Future<Product?> findProductByTenantId({required String tenantId}) async {
    final query = Query(where: [Where('bindedToTenantId').isExactly(tenantId)]);
    final result = await repository.get<Product>(query: query);
    return result.firstOrNull;
  }
}
