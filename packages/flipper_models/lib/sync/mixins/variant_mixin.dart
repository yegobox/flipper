import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/interfaces/variant_interface.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:uuid/uuid.dart';

mixin VariantMixin implements VariantInterface {
  Repository get repository;

  bool get isMobileDevice => isAndroid || isIos;

  @override
  Future<Variant?> getVariant({
    String? id,
    String? modrId,
    String? name,
    String? itemCd,
    String? bcd,
    String? productId,
    String? taskCd,
    String? itemClsCd,
    String? itemNm,
    String? stockId,
    bool fetchRemote = false,
  }) async {
    // Capella/Ditto first only for bulk (fetchRemote): catalog may exist in
    // Ditto while Brick/Turso lags. Interactive POS must stay local-first so a
    // miss does not pay Capella's sync-wait path.
    if (fetchRemote) {
      try {
        final fromDitto = await ProxyService.getStrategy(Strategy.capella)
            .getVariant(
              id: id,
              modrId: modrId,
              name: name,
              itemCd: itemCd,
              bcd: bcd,
              productId: productId,
              taskCd: taskCd,
              itemClsCd: itemClsCd,
              itemNm: itemNm,
              stockId: stockId,
              fetchRemote: true,
            );
        if (fromDitto != null) return fromDitto;
      } catch (e, st) {
        talker.warning(
          'getVariant Capella/Ditto lookup failed, trying local Brick: $e\n$st',
        );
      }
    }

    String branchId = ProxyService.box.getBranchId()!;
    final query = Query(
      where: [
        if (productId != null)
          Where('productId', value: productId, compare: Compare.exact),
        if (id != null) Where('id').isExactly(id),
        if (modrId != null) ...[
          Where('modrId', value: modrId, compare: Compare.exact),
          Where('branchId').isExactly(branchId),
        ] else if (name != null) ...[
          Where('name', value: name, compare: Compare.exact),
          Where('branchId').isExactly(branchId),
        ] else if (bcd != null) ...[
          Where('bcd', value: bcd, compare: Compare.exact),
          Where('branchId').isExactly(branchId),
        ] else if (itemCd != null && itemClsCd != null && itemNm != null) ...[
          Where('itemCd').isExactly(itemCd),
          Where('itemClsCd').isExactly(itemClsCd),
          Where('itemNm').isExactly(itemNm),
          Where('branchId').isExactly(branchId),
        ] else if (taskCd != null) ...[
          Where('taskCd').isExactly(taskCd),
          Where('branchId').isExactly(branchId),
        ] else if (stockId != null) ...[
          Where('stockId').isExactly(stockId),
        ],
      ],
    );
    // localOnly: avoid Supabase hydrate of Variant→Stock (Turso FK races).
    // Stock quantities live in Capella/Ditto — Brick associations often lag and
    // caused false "no stock available to transfer" while POS tiles showed qty.
    final variant = (await repository.get<Variant>(
      query: query,
      policy: OfflineFirstGetPolicy.localOnly,
    )).firstOrNull;
    if (variant == null) return null;
    await _attachCapellaStockOntoVariant(variant);
    return variant;
  }

  Future<void> _attachCapellaStockOntoVariant(Variant variant) async {
    final sid = variant.stockId?.trim();
    if (sid == null || sid.isEmpty) return;
    try {
      final stock = await ProxyService.getStrategy(
        Strategy.capella,
      ).getStockById(id: sid);
      if (stock == null || stock.branchId.trim().isEmpty) return;
      variant.stock = stock;
    } catch (e, st) {
      talker.warning('_attachCapellaStockOntoVariant($sid) failed: $e\n$st');
    }
  }

  @override
  Future<Map<String, Variant>> batchGetVariantsByIds(List<String> ids) async {
    final unique = ids
        .where((id) => id.trim().isNotEmpty)
        .map((id) => id.trim())
        .toSet()
        .toList();
    if (unique.isEmpty) return {};

    final branchId = ProxyService.box.getBranchId()!;
    try {
      final variants = await repository.get<Variant>(
        query: Query(
          where: [
            Where('branchId').isExactly(branchId),
            Where('id').isIn(unique),
          ],
        ),
        policy: OfflineFirstGetPolicy.localOnly,
      );
      final out = <String, Variant>{};
      for (final v in variants) {
        if (v.id.isEmpty) continue;
        out[v.id] = v;
      }
      return out;
    } catch (e, st) {
      talker.error('batchGetVariantsByIds: $e\n$st');
      return {};
    }
  }

  @override
  Future<PagedVariants> variants({
    required String branchId,
    String? productId,
    int? page,
    String? variantId,
    String? name,
    String? pchsSttsCd,
    String? bcd,
    String? purchaseId,
    int? itemsPerPage,
    String? imptItemSttsCd,
    bool forPurchaseScreen = false,
    bool excludeApprovedInWaitingOrCanceledItems = false,
    bool fetchRemote = false,
    bool forImportScreen = false,
    bool? stockSynchronized,
    List<String>? taxTyCds,
    bool scanMode = false,
    String? itemTyCd,

    /// Skips the COUNT(*) pass when the caller already knows the total for this
    /// filter (page switching re-uses the count taken on the first page).
    bool countTotal = true,

    /// Not applied here: the POS grid reads Capella.
    bool? inStock,

    /// Not applied here either, for the same reason.
    List<String>? excludeVariantIds,
  }) async {
    try {
      final List<WhereCondition> conditions = [
        Where('branchId').isExactly(branchId),
        if (productId == null && variantId == null)
          Where('assigned').isExactly(false),
      ];

      // Apply taxTyCds filter FIRST and ensure it's always respected
      if (taxTyCds != null &&
          taxTyCds.isNotEmpty &&
          (name != null && name.isNotEmpty)) {
        conditions.add(Where('taxTyCd').isIn(taxTyCds));
      }

      if (forImportScreen) {
        conditions.addAll([
          Where('imptItemSttsCd').isExactly("2"),
          Or('imptItemSttsCd').isExactly("3"),
          Or('imptItemSttsCd').isExactly("4"),
          Or('dclDe').isNot(null),
        ]);
      } else if (forPurchaseScreen) {
        conditions.add(Where('pchsSttsCd').isIn(["01", "02", "04", "03"]));
      } else if (variantId != null) {
        conditions.add(Where('id').isExactly(variantId));
      } else if (name != null && name.isNotEmpty) {
        // One of: variant name, product title, or barcode (substring).
        // Use [Where] then [Or] so SQL is (... OR ... OR ...), not three ANDed LIKEs.
        final key = name.toLowerCase();
        conditions.add(
          WherePhrase([
            Where('name').contains(key),
            Or('productName').contains(key),
            Or('bcd').isExactly(key),
          ], isRequired: true),
        );
      } else if (stockSynchronized != null) {
        conditions.add(Where('stockSynchronized').isExactly(stockSynchronized));
      } else if (purchaseId != null) {
        conditions.add(Where('purchaseId').isExactly(purchaseId));
      } else if (productId != null) {
        conditions.add(Where('productId').isExactly(productId));
      } else if (pchsSttsCd != null) {
        conditions.add(Where('pchsSttsCd').isExactly(pchsSttsCd));
      }
      // General fetch conditions if no specific filter is applied
      else if (name == null &&
          bcd == null &&
          variantId == null &&
          productId == null &&
          pchsSttsCd == null &&
          imptItemSttsCd == null &&
          stockSynchronized == null &&
          purchaseId == null &&
          !forImportScreen &&
          !forPurchaseScreen) {
        conditions.addAll([
          Where('name').isNot(TEMP_PRODUCT),
          Where('productName').isNot(CUSTOM_PRODUCT),
        ]);
        if (excludeApprovedInWaitingOrCanceledItems) {
          conditions.add(Where('pchsSttsCd').isExactly("01"));
          if (purchaseId != null) {
            conditions.add(Where('purchaseId').isExactly(purchaseId));
          }
        }
      }

      if (itemTyCd != null) {
        conditions.add(Where('itemTyCd').isExactly(itemTyCd));
      }

      // When fetching remotely, exclude variants with stockSynchronized = false
      if (fetchRemote) {
        conditions.add(Where('stockSynchronized').isNot(false));
      }

      final query = Query(
        where: conditions,
        orderBy: [const OrderBy('lastTouched', ascending: false)],
      );

      /// when fetching remotely, use the same query but with Hydrate policy
      List<Variant> fetchedVariants = await repository.get<Variant>(
        query: query,
        policy: fetchRemote
            ? OfflineFirstGetPolicy.alwaysHydrate
            : OfflineFirstGetPolicy.localOnly,
      );

      // Defensively filter by branchId in case the query is not restrictive enough.
      fetchedVariants = fetchedVariants
          .where((v) => v.branchId == branchId)
          .toList();

      // Post-query filtering with taxTyCds validation
      if (!forImportScreen && !forPurchaseScreen) {
        fetchedVariants = fetchedVariants.where((v) {
          final isWaitingImport = v.imptItemSttsCd == "2";
          final isCancelledImport = v.imptItemSttsCd == "4";
          final isCancelledPurchase = v.pchsSttsCd == "04";
          final isWaitingPurchase = v.pchsSttsCd == "01";

          // First check status conditions - exclude these statuses
          final statusCheck =
              !isWaitingImport &&
              !isCancelledImport &&
              !isCancelledPurchase &&
              !isWaitingPurchase;

          // Then verify taxTyCds if provided
          if (taxTyCds != null && taxTyCds.isNotEmpty) {
            final taxTyCheck =
                v.taxTyCd != null && taxTyCds.contains(v.taxTyCd);
            return statusCheck && taxTyCheck;
          }

          return statusCheck;
        }).toList();
      }

      if (forImportScreen) {
        fetchedVariants = fetchedVariants.where((v) {
          final isImportItemSttsCdNull =
              v.imptItemSttsCd == null || v.imptItemSttsCd!.isEmpty;

          // Additional taxTyCds validation for import screen
          if (taxTyCds != null && taxTyCds.isNotEmpty) {
            final taxTyCheck =
                v.taxTyCd != null && taxTyCds.contains(v.taxTyCd);
            return !isImportItemSttsCdNull && taxTyCheck;
          }

          return !isImportItemSttsCdNull;
        }).toList();
      }

      // Final validation: Double-check taxTyCds filter wasn't bypassed
      if (taxTyCds != null && taxTyCds.isNotEmpty) {
        fetchedVariants = fetchedVariants.where((v) {
          return v.taxTyCd != null && taxTyCds.contains(v.taxTyCd);
        }).toList();
      }

      if (page != null && itemsPerPage != null) {
        final offset = page * itemsPerPage;
        final sliced = (offset >= fetchedVariants.length)
            ? <Variant>[]
            : fetchedVariants
                  .skip(offset)
                  .take(itemsPerPage)
                  .where((v) => v.branchId == branchId)
                  .toList();
        return PagedVariants(
          variants: sliced,
          totalCount: fetchedVariants.length,
        );
      }

      final results = fetchedVariants
          .where((v) => v.branchId == branchId)
          .toList();
      return PagedVariants(variants: results, totalCount: results.length);
    } catch (e, s) {
      talker.error(s);
      rethrow;
    }
  }

  /// Creates the Capella/Ditto stock document for a freshly persisted Brick stock
  /// row, when none exists yet.
  ///
  /// `repository.upsert<Stock>` never pushes into Ditto — Capella owns live qty at
  /// runtime and a stale Brick row would clobber it — so a stock row created here
  /// had no document behind it, and the next `updateStock` (which reads through
  /// Capella) failed with "stock <id> not found", losing the quantity typed in the
  /// variant editor. Existing documents are left untouched: only the absent case
  /// is created, so live on-hand qty is never overwritten.
  Future<void> _ensureCapellaStockDocument(Variant variant) async {
    final stock = variant.stock;
    if (stock == null || stock.id.isEmpty) return;
    final capella = ProxyService.getStrategy(Strategy.capella);
    try {
      if (await capella.getStockById(id: stock.id) != null) return;
      final currentStock = stock.currentStock ?? 0;
      await capella.saveStock(
        id: stock.id,
        variant: variant,
        productId: variant.productId ?? '',
        variantId: variant.id,
        branchId: stock.branchId.trim().isNotEmpty
            ? stock.branchId
            : variant.branchId,
        currentStock: currentStock,
        rsdQty: stock.rsdQty ?? currentStock,
        value: stock.value ?? currentStock * (variant.retailPrice ?? 0),
      );
    } catch (e, st) {
      talker.warning(
        'addVariant: could not create Capella stock document ${stock.id}: $e\n$st',
      );
    }
  }

  @override
  Future<int> addVariant({
    required List<Variant> variations,
    required String branchId,
    required bool skipRRaCall,
    String operation = 'create',
  }) async {
    final results = await Future.wait(
      variations.map((variant) async {
        try {
          // Create a new variant with a UUID if one doesn't exist
          var variantToSave = variant.id.isEmpty
              ? variant.copyWith(id: const Uuid().v4(), branchId: branchId)
              : variant.copyWith(branchId: branchId);

          // Persist Stock first and keep the returned instance (with primaryKey)
          // so Variant's stock_Stock_brick_id FK points at a committed row.
          if (variantToSave.stock != null) {
            if (variantToSave.stock!.id.isEmpty) {
              final newStockId = const Uuid().v4();
              final updatedStock = variantToSave.stock!.copyWith(
                id: newStockId,
              );
              final savedStock = await repository.upsert<Stock>(updatedStock);
              variantToSave = variantToSave.copyWith(
                stock: savedStock,
                stockId: newStockId,
              );
            } else {
              final savedStock = await repository.upsert<Stock>(
                variantToSave.stock!,
              );
              variantToSave = variantToSave.copyWith(
                stock: savedStock,
                stockId: savedStock.id,
              );
            }
            await _ensureCapellaStockDocument(variantToSave);
          }
          // Round before the single upsert. This used to upsert, round, then
          // upsert the same row again, doubling the Brick write plus its Ditto
          // mirror for every variant on every save. The persisted row is
          // identical either way — the second write always won.
          if (variantToSave.splyAmt != null) {
            variantToSave.splyAmt = variantToSave.splyAmt!.toPrecision(0);
          }
          await repository.upsert<Variant>(variantToSave);
          if (skipRRaCall || variant.ebmSynced == true) {
            // A caller that bypasses RRA (a personal-local product) is not an
            // item RRA already has.
            RraItemTelemetry.skipped(
              operation: operation,
              reason: variant.ebmSynced == true
                  ? 'already_registered'
                  : 'caller_skipped',
              variantId: variantToSave.id,
            );
            return;
          }
          final persisted = (await repository.get<Variant>(
            query: Query(where: [Where('id').isExactly(variantToSave.id)]),
          )).firstOrNull;
          if (persisted?.ebmSynced == true) {
            variant.ebmSynced = true;
            RraItemTelemetry.skipped(
              operation: operation,
              reason: 'already_registered',
              variantId: variantToSave.id,
            );
            return;
          }

          final isTaxEnabled = await ProxyService.legacyStrategy.isTaxEnabled(
            businessId: ProxyService.box.getBusinessId()!,
            branchId: ProxyService.box.getBranchId()!,
          );

          if (!isTaxEnabled) {
            // Not reported: at a shop without EBM this fires for every variant
            // of every save, thousands of events for a bulk import.
            return;
          }

          // Only fetch EBM once we know an RRA registration is actually needed.
          final ebm = await ProxyService.legacyStrategy.ebm(
            branchId: ProxyService.box.getBranchId()!,
          );
          final taxUrl = ebm?.taxServerUrl;
          if (ebm == null || taxUrl == null || taxUrl.isEmpty) {
            // Offline with no cached EBM row, or EBM not configured: the item
            // saves locally and is not registered. Say so instead of crashing
            // on a null check.
            RraItemTelemetry.skipped(
              operation: operation,
              reason: ebm == null ? 'no_ebm_row' : 'no_tax_server_url',
              variantId: variantToSave.id,
            );
            return;
          }

          // A blank remote URL must not replace the configured one.
          final String serverUrl = pickTaxServerUrl(
            taxUrl,
            ebm.remoteServerUrl,
            useRemote: vsdcIsRemote,
          )!;

          await registerVariantWithRraForAdd(
            repository: repository,
            branchId: branchId,
            variantToSave: variantToSave,
            variantInput: variant,
            serverUrl: serverUrl,
            ebm: ebm,
            operation: operation,
            ditto: DittoService.instance.dittoInstance,
            trackRegState: true,
          );
        } catch (e, stackTrace) {
          talker.error('Error adding variant', e, stackTrace);
          rethrow;
        }
      }),
    );

    return results.length;
  }

  @override
  Future<List<IUnit>> units({required String branchId}) async {
    return await repository.get<IUnit>(
      query: Query(where: [Where('branchId').isExactly(branchId)]),
    );
  }

  @override
  Future<int> addUnits<T>({required List<Map<String, dynamic>> units}) async {
    final branchId = ProxyService.box.getBranchId()!;

    try {
      for (Map map in units) {
        final existingUnit = (await repository.get<IUnit>(
          query: Query(
            where: [
              Where('name').isExactly(map['name']),
              Where('branchId').isExactly(branchId),
            ],
          ),
        )).firstOrNull;

        if (existingUnit == null) {
          final unit = IUnit(
            active: map['active'],
            branchId: branchId,
            name: map['name'],
            lastTouched: DateTime.now().toUtc(),
            value: map['value'],
          );

          // Add the unit to db
          await repository.upsert<IUnit>(unit);
        }
      }

      return 200;
    } catch (e) {
      rethrow;
    }
  }

  @override
  FutureOr<void> updateVariant({
    required List<Variant> updatables,
    String? color,
    String? taxTyCd,
    String? variantId,
    double? newRetailPrice,
    double? retailPrice,
    Map<String, String>? rates,
    double? supplyPrice,
    Map<String, String>? dates,
    String? selectedProductType,
    String? productId,
    String? categoryId,
    String? productName,
    String? unit,
    String? pkgUnitCd,
    double? dcRt,
    DateTime? expirationDate,
    double? prc,
    bool updateIo = true,
    double? dftPrc,
    num? approvedQty,
    num? invoiceNumber,
    Purchase? purchase,
    String? propertyTyCd,
    String? roomTypeCd,
    String? ttCatCd,
    bool? ebmSynced,
  }) async {
    if (variantId != null) {
      Variant? variant = await getVariant(id: variantId);
      if (variant != null) {
        variant.productName = productName ?? variant.productName;
        variant.productId = productId ?? variant.productId;
        variant.taxTyCd = taxTyCd ?? variant.taxTyCd;
        variant.taxName = variant.taxTyCd; // Ensure taxName matches taxTyCd
        variant.unit = unit ?? variant.unit;
        variant.prc = variant.retailPrice;
        variant.dftPrc = variant.retailPrice;
        variant.propertyTyCd = variant.propertyTyCd ?? propertyTyCd;
        variant.roomTypeCd = variant.roomTypeCd ?? roomTypeCd;
        variant.ttCatCd = variant.ttCatCd ?? ttCatCd;
        variant.retailPrice = retailPrice ?? variant.retailPrice;
        variant.supplyPrice = supplyPrice ?? variant.supplyPrice;
        repository.upsert(variant);
      }
      return;
    }
    try {
      Category? category = await ProxyService.legacyStrategy.category(
        id: categoryId ?? "",
      );
      // loop through all variants and update all with retailPrice and supplyPrice

      for (var i = 0; i < updatables.length; i++) {
        final name = (productName ?? updatables[i].productName)!;
        updatables[i].productName = name;
        if (updatables[i].stock == null && updatables[i].itemTyCd != "3") {
          await addStockToVariant(variant: updatables[i]);
        } else if (updatables[i].stock != null &&
            updatables[i].itemTyCd != "3") {
          await repository.upsert<Stock>(updatables[i].stock!);
        }

        if (updatables[i].itemCd == null ||
            updatables[i].itemCd?.isEmpty == true ||
            updatables[i].pchsSttsCd == "01" ||
            updatables[i].pchsSttsCd == "03" ||
            updatables[i].pchsSttsCd == "04" ||
            updatables[i].pchsSttsCd == "1" ||
            updatables[i].imptItemSttsCd == "4" ||
            updatables[i].imptItemSttsCd == "2" ||
            updatables[i].assigned == true) {
          updatables[i].ebmSynced = true;
        }

        updatables[i].name = name;
        updatables[i].categoryId = category?.id ?? updatables[i].categoryId;
        updatables[i].categoryName =
            category?.name ?? updatables[i].categoryName;
        updatables[i].itemStdNm = name;
        updatables[i].spplrItemNm = name;
        updatables[i].prc = newRetailPrice == null
            ? updatables[i].retailPrice
            : newRetailPrice;
        updatables[i].dftPrc = newRetailPrice == null
            ? updatables[i].retailPrice
            : newRetailPrice;
        if (color != null) {
          updatables[i].color = color;
        }
        updatables[i].bhfId = updatables[i].bhfId ?? "00";
        updatables[i].itemNm = name;
        updatables[i].expirationDate = expirationDate;
        if (dcRt != null) {
          updatables[i].dcRt = dcRt;
        }
        updatables[i].ebmSynced = ebmSynced ?? false;
        updatables[i].retailPrice = newRetailPrice == null
            ? updatables[i].retailPrice
            : newRetailPrice;
        if (selectedProductType != null) {
          updatables[i].itemTyCd = selectedProductType;
        }

        // Update taxTyCd and ensure taxName matches if provided
        if (taxTyCd != null) {
          updatables[i].taxTyCd = taxTyCd;
          updatables[i].taxName = taxTyCd; // Ensure taxName matches taxTyCd
        }

        updatables[i].expirationDate = dates?[updatables[i].id] == null
            ? null
            : DateTime.tryParse(dates![updatables[i].id]!);

        if (retailPrice != null && newRetailPrice == null) {
          updatables[i].retailPrice = retailPrice;
        }
        if (supplyPrice != null) {
          updatables[i].supplyPrice = supplyPrice;
        }

        updatables[i].lastTouched = DateTime.now().toUtc();
        updatables[i].qty = (approvedQty ?? updatables[i].stock?.currentStock)
            ?.toDouble();
        await repository.upsert<Variant>(updatables[i]);
      }
    } catch (e, stackTrace) {
      talker.error('Error updating variant', e, stackTrace);
      rethrow;
    }
  }

  @override
  FutureOr<Variant> addStockToVariant({
    required Variant variant,
    Stock? stock,
  }) async {
    if (stock == null) {
      final newStock = Stock(
        id: const Uuid().v4(),
        currentStock: variant.qty ?? 0,
        branchId: variant.branchId,
        lastTouched: DateTime.now().toUtc(),
      );
      final savedStock = await repository.upsert<Stock>(newStock);
      variant.stock = savedStock;
      variant.stockId = savedStock.id;
    } else {
      final savedStock = await repository.upsert<Stock>(stock);
      variant.stock = savedStock;
      variant.stockId = savedStock.id;
    }
    return await repository.upsert<Variant>(variant);
  }

  @override
  Future<List<Variant>> getExpiredItems({
    required String branchId,
    int? daysToExpiry,
    int? limit,
  }) async {
    try {
      talker.debug('Fetching expired items for branch $branchId');

      // Calculate the date threshold for expiring soon items
      final now = DateTime.now().toUtc();
      final expiryThreshold = daysToExpiry != null
          ? now.add(Duration(days: daysToExpiry))
          : now;

      // Create a query to find variants with expiration dates before or on the threshold
      final query = Query(
        where: [
          Where('branchId').isExactly(branchId),
          Where('expirationDate').isNot(null),
        ],
      );

      // Get variants from the repository
      final variants = await repository.get<Variant>(
        query: query,
        policy: OfflineFirstGetPolicy.localOnly,
      );

      // Filter variants by expiration date
      final filteredVariants = variants
          .where(
            (variant) =>
                variant.expirationDate != null &&
                (variant.expirationDate!.isBefore(expiryThreshold) ||
                    variant.expirationDate!.isAtSameMomentAs(expiryThreshold)),
          )
          .toList();

      // Apply limit if specified
      final limitedVariants = limit != null && limit < filteredVariants.length
          ? filteredVariants.take(limit).toList()
          : filteredVariants;

      // Fetch stock data for each variant if needed
      for (final variant in limitedVariants) {
        if (variant.stockId != null && variant.stock == null) {
          try {
            final stockResult = await repository.get<Stock>(
              query: Query(where: [Where('id').isExactly(variant.stockId!)]),
              policy: OfflineFirstGetPolicy.localOnly,
            );

            if (stockResult.isNotEmpty) {
              variant.stock = stockResult.first;
            }
          } catch (e) {
            talker.warning(
              'Could not load stock for variant ${variant.id}: $e',
            );
          }
        }
      }

      talker.debug('Found ${limitedVariants.length} expired or expiring items');
      return limitedVariants;
    } catch (e, stackTrace) {
      talker.error('Error fetching expired items: $e', e, stackTrace);
      return [];
    }
  }

  @override
  Future<List<Variant>> variantsByStockId({required String stockId}) async {
    return await repository.get<Variant>(
      query: Query(where: [Where('stockId').isExactly(stockId)]),
    );
  }
}
