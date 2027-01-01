import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/sku/sku_service.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/product_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/sync/utils/bulk_desktop_variant_prep.dart';
import 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart';
import 'package:flipper_models/sync/utils/rra_not_answering_save.dart';
import 'package:supabase_models/brick/models/all_models.dart' as newMod;
import 'package:flipper_services/locator.dart' as loc;

mixin ProductMixin {
  final ProductService productService = loc.getIt<ProductService>();
  ProductAnalytics get analytics => ProxyService.productAnalytics;
  String currentColor = '#0984e3';
  double _discountRate = 0;
  double get discountRate => _discountRate;

  String? _expirationDate = null;

  String? get expirationDate => _expirationDate;

  set expirationDate(String? expirationDate) {
    _expirationDate = expirationDate;
  }

  set discountRate(double discountRate) {
    _discountRate = discountRate;
  }

  Future<void> addVariant({
    List<Variant>? variations,
    required String packagingUnit,
    Map<String, String>? rates,
    Map<String, String>? dates,
    double? retailPrice,
    double? supplyPrice,
    bool preserveVariationFields = false,
    required String countryofOrigin,
    required String productName,
    required String selectedProductType,
    String? color,
    Product? product,
    String? propertyTyCd,
    String? roomTypeCd,
    String? ttCatCd,
    required Function(List<Variant> variantions) onCompleteCallback,
    required ScannViewModel model,
    String? categoryId,
  }) async {
    if (product == null) return;

    ///loop variations add pkgUnitCd this come from UI but a lot of
    ///EBM fields will be hard coded to simplify the UI, so we will loop the variation
    ///and add some missing fields to simplify the UI
    Business? business = await ProxyService.strategy.getBusiness(
      businessId: ProxyService.box.getBusinessId()!,
    );
    try {
      // find the related product to update its name

      ProxyService.strategy.updateProduct(
        categoryId: categoryId,
        productId: product.id,
        name: productName,
        branchId: ProxyService.box.getBranchId()!,
        businessId: ProxyService.box.getBusinessId()!,
      );
      // get the category
      Category? category;
      if (categoryId == null || categoryId.isEmpty) {
        category = await ProxyService.strategy.ensureUncategorizedCategory(
          branchId: ProxyService.box.getBranchId()!,
        );
        categoryId = category.id;
      } else {
        category = await ProxyService.strategy.category(id: categoryId);
      }
      List<Variant> updatables = [];
      // SKUs already held by this product's variants: a variant without one
      // takes the next suffix of a sibling's SKU (BEV-00042-02) or a fresh
      // number. Local only, so saving works offline.
      final siblingSkus = <String?>[
        for (final v in variations!)
          if ((v.sku ?? '').trim().isNotEmpty) v.sku!.trim(),
        ...await productVariantSkus(
          productId: product.id,
          branchId: ProxyService.box.getBranchId()!,
        ),
      ];
      for (var i = 0; i < variations.length; i++) {
        final existing = variations[i];
        final hasSku = (existing.sku ?? '').trim().isNotEmpty;
        final SkuAssignment skuAssignment = hasSku
            ? SkuAssignment.value(existing.sku!.trim())
            : await assignVariantSku(
                businessId: business?.id ?? product.businessId,
                siblingSkus: siblingSkus,
                skuPrefix: category?.skuPrefix,
                categoryName: category?.name,
              );
        if (!hasSku && skuAssignment.sku != null) {
          siblingSkus.add(skuAssignment.sku);
        }
        final pkgCode = resolveRraPackagingUnitCode(
          packagingUnit,
          fallback: existing.pkgUnitCd ?? 'CT',
        );

        final rateText = rates != null ? rates[existing.id] : null;
        final discountText =
            rateText ?? model.getDiscountController(existing.id).text;
        final dcRt = double.tryParse(discountText) ?? 0;

        final effectiveRetailPrice = preserveVariationFields
            ? (existing.retailPrice ?? retailPrice)
            : retailPrice;
        final effectiveSupplyPrice = preserveVariationFields
            ? (existing.supplyPrice ?? supplyPrice)
            : supplyPrice;

        if (existing.taxTyCd == null || existing.taxTyCd!.isEmpty) {
          throw Exception(
            'Fatal Error: Tax type (taxTyCd) must be set for variant ${existing.id}. This is a required field.',
          );
        }

        final vn = existing.name.trim();
        final isUnsetOrPlaceholder =
            vn.isEmpty || vn == TEMP_PRODUCT || vn == CUSTOM_PRODUCT;
        var displayName = existing.name.trim();
        if (!preserveVariationFields || isUnsetOrPlaceholder) {
          displayName = productName;
        }
        var displayItemNm = existing.itemNm?.trim() ?? '';
        if (displayItemNm.isEmpty ||
            displayItemNm.toLowerCase() == 'null' ||
            (!preserveVariationFields || isUnsetOrPlaceholder)) {
          displayItemNm = displayName.isNotEmpty ? displayName : productName;
        }

        final prepared = await prepareBulkVariantLikeDesktopAdd(
          product: product,
          productName: productName,
          branchId: ProxyService.box.getBranchId()!,
          taxTyCd: existing.taxTyCd!,
          itemClsCd: existing.itemClsCd ?? '5020230602',
          itemTyCd: selectedProductType,
          retailPrice: effectiveRetailPrice ?? 0,
          supplyPrice: effectiveSupplyPrice ?? 0,
          // The barcode is the manufacturer's code; never fall back to the SKU.
          barCode: existing.bcd ?? existing.barCode,
          skuAssignment: skuAssignment,
          countryCode: countryofOrigin.trim().isNotEmpty
              ? countryofOrigin.trim()
              : 'RW',
          packagingUnitCode: pkgCode,
          categoryId: categoryId,
          categoryName: category?.name,
          business: business,
          preserveVariantId: existing.id.isNotEmpty ? existing.id : null,
        );

        prepared
          ..color = color ?? existing.color
          ..name = displayName
          ..itemNm = displayItemNm
          ..itemStdNm = productName
          ..regrNm = productName
          ..spplrItemNm = productName
          ..modrNm = displayName
          ..dcRt = dcRt
          ..itemSeq = i + 1
          ..ttCatCd = ttCatCd
          ..propertyTyCd = propertyTyCd
          ..roomTypeCd = roomTypeCd
          ..stock = existing.stock
          ..stockId = existing.stockId
          ..imageUrl = existing.imageUrl
          ..barCode = existing.barCode
          ..bcd = existing.bcd ?? prepared.bcd
          ..ebmSynced = existing.ebmSynced ?? false;

        if (existing.itemCd != null && existing.itemCd!.trim().isNotEmpty) {
          prepared.itemCd = existing.itemCd;
        }

        if (existing.addInfo != null &&
            existing.addInfo!.trim().startsWith('asset:')) {
          prepared.addInfo = existing.addInfo;
        }

        // A service carries no stock: never save a quantity typed before the
        // type was switched to Service.
        final isService = isServiceItemType(selectedProductType);
        if (isService) {
          existing.qty = 0;
          existing.rsdQty = 0;
          existing.stock?.currentStock = 0;
          existing.stock?.rsdQty = 0;
          prepared
            ..qty = 0
            ..rsdQty = 0;
        }
        final double stockQty = isService
            ? 0.0
            : (existing.stock?.currentStock ?? existing.qty ?? 0);
        if (stockQty > 0) {
          prepared.qty = stockQty;
          prepared.rsdQty = stockQty;
        }

        _applyPreparedVariantFields(existing, prepared);
        if (!hasSku) {
          existing
            ..sku = skuAssignment.sku
            ..skuPending = skuAssignment.pending;
        }
        updatables.add(existing);
      }

      // RRA not answering still saved the item: finish the save, then say so.
      // Each variant on its own, so one variant's silence cannot hide
      // another's refusal.
      final branchId = ProxyService.box.getBranchId()!;
      final rraSilence = await rraNotAnsweringOfEach(
        updatables,
        (Variant variant) => ProxyService.strategy.addVariant(
          skipRRaCall: false,
          variations: [variant],
          branchId: branchId,
        ),
      );

      // Quantities typed in the variant sheet are held back until the stock rows
      // exist; write them through updateStock so the milli COUNTER matches.
      await model.flushPendingStockQuantities();

      model.notifyListeners();

      onCompleteCallback(updatables);
      rethrowRraSilence(rraSilence);
    } catch (e, s) {
      talker.error(e);
      talker.error(s);
      rethrow;
    }
  }

  void _applyPreparedVariantFields(Variant target, Variant source) {
    target
      ..id = source.id
      ..itemCd = source.itemCd
      ..itemClsCd = source.itemClsCd
      ..itemTyCd = source.itemTyCd
      ..taxTyCd = source.taxTyCd
      ..taxName = source.taxName
      ..taxPercentage = source.taxPercentage
      ..pkgUnitCd = source.pkgUnitCd
      ..qtyUnitCd = source.qtyUnitCd
      ..orgnNatCd = source.orgnNatCd
      ..color = source.color
      ..name = source.name
      ..itemNm = source.itemNm
      ..itemStdNm = source.itemStdNm
      ..regrNm = source.regrNm
      ..regrId = source.regrId
      ..modrNm = source.modrNm
      ..modrId = source.modrId
      ..spplrItemNm = source.spplrItemNm
      ..dcRt = source.dcRt
      ..itemSeq = source.itemSeq
      ..retailPrice = source.retailPrice
      ..supplyPrice = source.supplyPrice
      ..prc = source.prc
      ..dftPrc = source.dftPrc
      ..splyAmt = source.splyAmt
      ..tin = source.tin
      ..bhfId = source.bhfId
      ..ebmSynced = source.ebmSynced
      ..stockSynchronized = source.stockSynchronized
      ..qty = source.qty
      ..rsdQty = source.rsdQty
      ..categoryId = source.categoryId
      ..categoryName = source.categoryName
      ..productId = source.productId
      ..productName = source.productName
      ..branchId = source.branchId
      ..useYn = source.useYn
      ..isrcAplcbYn = source.isrcAplcbYn
      ..addInfo = source.addInfo
      ..ttCatCd = source.ttCatCd
      ..propertyTyCd = source.propertyTyCd
      ..roomTypeCd = source.roomTypeCd;
  }

  Future<double> setTaxPercentage(Variant variant) async {
    newMod.Configurations? configurations = await ProxyService.strategy
        .getByTaxType(taxtype: variant.taxTyCd!);
    return configurations?.taxPercentage ?? 0;
  }

  Future<Product?> saveProduct({
    required Product mproduct,
    required bool inUpdateProcess,
    required String productName,
    required String color,
  }) async {
    try {
      Category? activeCat = await ProxyService.strategy.activeCategory(
        branchId: ProxyService.box.getBranchId()!,
      );

      await ProxyService.strategy.updateProduct(
        productId: mproduct.id,
        name: productName,
        color: color,
        branchId: ProxyService.box.getBranchId()!,
        businessId: ProxyService.box.getBusinessId()!,
      );
      if (activeCat != null) {
        ProxyService.strategy.updateCategory(
          categoryId: activeCat.id,
          active: false,
          focused: false,
        );
      }
      final saved = await ProxyService.strategy.getProduct(
        id: mproduct.id,
        branchId: ProxyService.box.getBranchId()!,
        businessId: ProxyService.box.getBusinessId()!,
      );
      // Only once it saved, and an edit is not a new product.
      analytics.track(
        inUpdateProcess
            ? AnalyticsEvents.productUpdated
            : AnalyticsEvents.productCreated,
        properties: const {
          'feature_name': 'product_creation',
          'source': 'product_mixin',
        },
      );
      return saved;
    } catch (e, s) {
      talker.warning(e);
      talker.error(s);
      rethrow;
    }
  }
}
