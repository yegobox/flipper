// ScannViewModel.dart (Revised)
import 'dart:async';
import 'dart:developer';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/random.dart';
import 'package:flipper_models/sku/sku_service.dart';
import 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart';
import 'package:flipper_models/sync/utils/rra_not_answering_save.dart';
import 'package:flipper_models/sync/utils/stock_io_util.dart';
import 'package:flipper_models/view_models/mixins/rraConstants.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:intl/intl.dart';

import 'package:talker_flutter/talker_flutter.dart';
import 'package:flutter/material.dart';

class ScannViewModel extends ProductViewModel with RRADEFAULTS {
  @override
  void setProductName({String? name}) {
    if (name == null) return;
    final trimmed = name.trim();
    for (final v in scannedVariants) {
      final n = v.name.trim();
      if (n.isEmpty || n == TEMP_PRODUCT) {
        v.name = trimmed;
        v.productName = trimmed;
        v.regrNm = trimmed;
      }
    }
    super.setProductName(name: name);
  }

  final Map<String, bool> _selectedVariants = {};
  final Map<String, TextEditingController> _discountControllers = {};
  final Map<String, TextEditingController> _dateControllers = {};
  final Map<String, TextEditingController> _lowStockControllers = {};
  final Map<String, TextEditingController> _priceControllers = {};

  // Toggles selection for a specific variant.
  void toggleSelect(String variantId) {
    // Absent means "not selected" — the map is only ever populated by toggling,
    // so `!_selectedVariants[variantId]!` threw on the first tap of any row that
    // had not been through toggleSelectAll. Matches [isSelected]'s `?? false`.
    _selectedVariants[variantId] = !(_selectedVariants[variantId] ?? false);
    notifyListeners();
  }

  // Checks if a specific variant is selected.
  bool isSelected(String variantId) {
    return _selectedVariants[variantId] ?? false;
  }

  // Toggles selection for all variants.
  void toggleSelectAll(List<Variant> scannedVariants, bool selectAll) {
    for (var variant in scannedVariants) {
      _selectedVariants[variant.id] = selectAll;
    }
    notifyListeners();
  }

  // Returns the selection state for all variants.
  bool selectAll(List<Variant> variants) {
    return variants.every((variant) => _selectedVariants[variant.id] ?? false);
  }

  // Updates the tax type for a variant.
  Future<void> updateTax(Variant variant, String newTaxType) async {
    print('ScannViewModel.updateTax called with: ${variant.id}, $newTaxType');
    try {
      String branchId = ProxyService.box.getBranchId()!;
      // 3. Update the local scannedVariants list by creating a copy of the variant with new taxtype.
      final index = scannedVariants.indexWhere((v) => v.id == variant.id);
      if (index != -1) {
        final existingVariant = scannedVariants[index]; //Get existing variant
        final boxBhfId = await ProxyService.box.bhfId();
        final ebmRow = await ProxyService.strategy.ebm(branchId: branchId);
        final coercedBhfId = _coerceBhfId(
          boxBhfId,
          ebmRow?.bhfId,
          existingVariant.bhfId,
        );
        scannedVariants[index] = Variant(
          id: existingVariant.id,
          stockId: existingVariant.stock?.id ?? existingVariant.stockId,
          stock: existingVariant.stock != null
              ? existingVariant.stock!.copyWith(
                  lastTouched: DateTime.now().toUtc(),
                )
              : null,
          taxPercentage: existingVariant.taxPercentage,
          name: existingVariant.name,
          color: existingVariant.color,
          sku: existingVariant.sku,
          skuPending: existingVariant.skuPending,
          skuConflict: existingVariant.skuConflict,
          productId: existingVariant.productId,
          unit: existingVariant.unit,
          productName: existingVariant.productName,
          branchId: existingVariant.branchId,
          taxName: existingVariant.taxName,
          itemSeq: existingVariant.itemSeq,
          isrccCd: existingVariant.isrccCd,
          isrccNm: existingVariant.isrccNm,
          isrcRt: existingVariant.isrcRt,
          isrcAmt: existingVariant.isrcAmt,
          taxTyCd: newTaxType, // Set the new tax type here
          bcd: existingVariant.bcd,
          itemClsCd: existingVariant.itemClsCd,
          itemTyCd: existingVariant.itemTyCd,
          itemStdNm: existingVariant.itemStdNm,
          orgnNatCd: existingVariant.orgnNatCd,
          pkg: existingVariant.pkg,
          itemCd: existingVariant.itemCd,
          pkgUnitCd: existingVariant.pkgUnitCd,
          qtyUnitCd: existingVariant.qtyUnitCd,
          itemNm: _coerceItemNm(existingVariant),
          prc: existingVariant.prc,
          splyAmt: existingVariant.splyAmt,
          tin: existingVariant.tin,
          bhfId: coercedBhfId,
          dftPrc: existingVariant.dftPrc,
          addInfo: existingVariant.addInfo,
          isrcAplcbYn: existingVariant.isrcAplcbYn,
          useYn: existingVariant.useYn,
          regrId: existingVariant.regrId,
          regrNm: existingVariant.regrNm,
          modrId: existingVariant.modrId,
          modrNm: existingVariant.modrNm,
          lastTouched: existingVariant.lastTouched,
          supplyPrice: existingVariant.supplyPrice,
          retailPrice: existingVariant.retailPrice,
          spplrItemClsCd: existingVariant.spplrItemClsCd,
          spplrItemCd: existingVariant.spplrItemCd,
          spplrItemNm: existingVariant.spplrItemNm,
          ebmSynced: existingVariant.ebmSynced,
          dcRt: existingVariant.dcRt,
          expirationDate: existingVariant.expirationDate,
          qty: existingVariant.qty,
          totWt: existingVariant.totWt,
          netWt: existingVariant.netWt,
          spplrNm: existingVariant.spplrNm,
          agntNm: existingVariant.agntNm,
          invcFcurAmt: existingVariant.invcFcurAmt,
          invcFcurCd: existingVariant.invcFcurCd,
          invcFcurExcrt: existingVariant.invcFcurExcrt,
          exptNatCd: existingVariant.exptNatCd,
          dclNo: existingVariant.dclNo,
          taskCd: existingVariant.taskCd,
          dclDe: existingVariant.dclDe,
          hsCd: existingVariant.hsCd,
          imptItemSttsCd: existingVariant.imptItemSttsCd,
          barCode: existingVariant.barCode,
          bcdU: existingVariant.bcdU,
          quantity: existingVariant.quantity,
          category: existingVariant.category,
          dcAmt: existingVariant.dcAmt,
          taxblAmt: existingVariant.taxblAmt,
          taxAmt: existingVariant.taxAmt,
          totAmt: existingVariant.totAmt,
          pchsSttsCd: existingVariant.pchsSttsCd,
          isShared: existingVariant.isShared,
        );
      }

      // 4. Notify listeners to rebuild the UI
      notifyListeners();
    } catch (e) {
      talker.error(e);
    }
  }

  /// Retail price controller for card-layout inline editing.
  TextEditingController getPriceController(String variantId) {
    if (!_priceControllers.containsKey(variantId)) {
      final variant = scannedVariants.firstWhere(
        (v) => v.id == variantId,
        orElse: () => Variant(
          id: variantId,
          name: '',
          branchId: ProxyService.box.getBranchId()!,
        ),
      );
      final price = variant.retailPrice;
      final text = price == null ? '' : price.toStringAsFixed(2);
      _priceControllers[variantId] = TextEditingController(text: text);
    }
    return _priceControllers[variantId]!;
  }

  /// Low stock / reorder threshold for table inline editing.
  TextEditingController getLowStockController(String variantId) {
    if (!_lowStockControllers.containsKey(variantId)) {
      final variant = scannedVariants.firstWhere(
        (v) => v.id == variantId,
        orElse: () => Variant(
          id: variantId,
          name: '',
          branchId: ProxyService.box.getBranchId()!,
        ),
      );
      final low = variant.stock?.lowStock;
      final text = low == null
          ? '0'
          : (low == low.roundToDouble()
                ? low.toInt().toString()
                : low.toString());
      _lowStockControllers[variantId] = TextEditingController(text: text);
    }
    return _lowStockControllers[variantId]!;
  }

  // Returns a TextEditingController for managing the discount of a variant.
  TextEditingController getDiscountController(
    String variantId, {
    int? defaultDiscount,
  }) {
    if (!_discountControllers.containsKey(variantId)) {
      // First check if this variant exists in scannedVariants and has a dcRt value
      final variant = scannedVariants.firstWhere(
        (v) => v.id == variantId,
        orElse: () => Variant(
          id: variantId,
          name: '',
          branchId: ProxyService.box.getBranchId()!,
        ),
      );

      // Use variant's dcRt if available, otherwise use defaultDiscount or 0
      final discountValue = variant.dcRt != null
          ? variant.dcRt!.toInt().toString()
          : defaultDiscount?.toString() ?? '0';

      _discountControllers[variantId] = TextEditingController(
        text: discountValue,
      );
    }
    return _discountControllers[variantId]!;
  }

  // Opens a date picker and returns the picked date.
  Future<DateTime?> pickDate(BuildContext context) async {
    return await showDatePicker(
      context: context,
      initialDate: DateTime.now().toUtc(),
      firstDate: DateTime(2023),
      lastDate: DateTime(2100),
    );
  }

  // Returns a TextEditingController for managing the expiration date of a variant.
  TextEditingController getDateController(
    String variantId, {
    DateTime? defaultDate,
  }) {
    if (!_dateControllers.containsKey(variantId)) {
      _dateControllers[variantId] = TextEditingController(
        text: defaultDate != null
            ? DateFormat('yyyy-MM-dd').format(defaultDate)
            : '',
      );
    }
    return _dateControllers[variantId]!;
  }

  // Determines whether to show the delete button for a variant.
  bool showDeleteButton(String variantId) {
    return isSelected(variantId);
  }

  // Disposes controllers when they are no longer needed.
  @override
  void dispose() {
    for (var controller in _discountControllers.values) {
      controller.dispose();
    }
    for (var controller in _dateControllers.values) {
      controller.dispose();
    }
    for (var controller in _lowStockControllers.values) {
      controller.dispose();
    }
    for (var controller in _priceControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  List<Variant> scannedVariants = [];
  double retailPrice = 0.0;
  double supplyPrice = 0.0;
  bool EBMenabled = false;
  List<String> pkgUnits = [];

  Future<void> initialize() async {
    setProductName(name: null);
    pkgUnits = RRADEFAULTS.packagingUnit;

    log((await ProxyService.box.bhfId()).toString(), name: "ScannViewModel");

    /// when ebm enabled,additional feature will start to appear on UI e.g when adding new product on desktop
    final bhfId = await ProxyService.box.bhfId();
    EBMenabled = ProxyService.box.tin() != -1 && (bhfId?.isNotEmpty ?? false);

    log(EBMenabled.toString(), name: "ScannViewModel");
    notifyListeners();
  }

  setScannedVariants(List<Variant> variants) {
    scannedVariants = variants;
    _stockOnRecord
      ..clear()
      ..addEntries(
        variants.map(
          (v) => MapEntry(v.id, v.stock?.currentStock ?? v.qty ?? 0),
        ),
      );
    // The baseline for a delta write is only ever a stock row that was really
    // loaded. `qty` or 0 is a guess (the stock may simply not have hydrated):
    // a real 10, typed 12 against a guessed 0 would add 12 and land on 22.
    _observedStock
      ..clear()
      ..addEntries(
        variants
            .where((v) => v.stock?.currentStock != null)
            .map((v) => MapEntry(v.id, v.stock!.currentStock!)),
      );
    notifyListeners();
  }

  /// What the operator saw on screen for each variant whose stock row was
  /// loaded: the baseline of the change they then type. See [_persistStockQuantity].
  final Map<String, double> _observedStock = {};

  /// Stock each loaded variant held when the editor opened it, by id. The
  /// editor zeroes a service's quantity in memory, so a guard that must
  /// respect stock already on record reads this instead.
  final Map<String, double> _stockOnRecord = {};

  /// The larger of the stock recorded when [variant] was loaded and the
  /// quantity now in the editor. A new, unsaved variant has only the latter.
  double stockOnRecord(Variant variant) {
    final inEditor = variant.stock?.currentStock ?? 0;
    final loaded = _stockOnRecord[variant.id] ?? 0;
    return loaded > inEditor ? loaded : inEditor;
  }

  /// Item type last chosen in the editor ([setProductType]); a variant scanned
  /// while that choice was being made still gets it.
  String? _selectedItemTyCd;

  /// Ditto/RRA reject null, empty, or literal "null" for [Variant.bhfId].
  ///
  /// The branch's EBM row wins: the box value is device-level and starts as
  /// "00" at login, and a variant sent to RRA under the wrong branch ID gets
  /// "900 Missing Header Information".
  String _coerceBhfId(
    String? fromBox,
    String? fromEbm,
    String? existingOnVariant,
  ) {
    for (final candidate in <String?>[fromEbm, fromBox, existingOnVariant]) {
      if (candidate == null) continue;
      final t = candidate.trim();
      if (t.isEmpty) continue;
      if (t.toLowerCase() == 'null') continue;
      return t;
    }
    return '00';
  }

  /// Ditto/RRA require non-empty [Variant.itemNm].
  String _coerceItemNm(Variant v, {String? productTitle}) {
    final raw = v.itemNm?.trim() ?? '';
    if (raw.isNotEmpty && raw.toLowerCase() != 'null') return raw;
    final n = v.name.trim();
    if (n.isNotEmpty) return n;
    final pt = productTitle?.trim() ?? '';
    if (pt.isNotEmpty) return pt;
    final pn = v.productName?.trim() ?? '';
    if (pn.isNotEmpty) return pn;
    return 'Item';
  }

  final talker = TalkerFlutter.init();

  Future<void> onScanItem({
    required String barCode,
    required bool isTaxExempted,
    required Product product,
    required double retailPrice,
    required double supplyPrice,
    required bool editmode,
    required String countryCode,

    /// Per-variant label (e.g. from Add variant sheet). When null/empty, falls back
    /// to the in-progress product title so desktop scan-only flow still works.
    String? variantDisplayName,
    double? lowStock,

    /// RRA item type of the product being edited ("2" goods, "3" service).
    /// Set on the new variant so the editor knows straight away that a
    /// service takes no stock.
    String itemTyCd = "2",
  }) async {
    String branchId = ProxyService.box.getBranchId()!;

    /// scan item if the same item is scanned more than once
    /// then its quantity will be incremented otherwise if the item is not found
    /// a new item will be created and added to the scannedVariants list
    for (var variant in scannedVariants) {
      if (variant.bcd == barCode) {
        // If found, update it
        variant.retailPrice = retailPrice;
        variant.supplyPrice = supplyPrice;
        if (!isServiceVariant(variant)) {
          variant.rsdQty = (variant.qty ?? 0) + 1;
          variant.qty = (variant.qty ?? 0) + 1;
        }
        if (variantDisplayName != null &&
            variantDisplayName.trim().isNotEmpty) {
          final label = variantDisplayName.trim();
          variant.name = label;
          variant.itemNm = label;
        }
        notifyListeners();
        return;
      }
    }
    talker.info(
      "Scanned or about to create variant with productId ${product.id}",
    );
    // If no matching variant was found, add a new one
    // Set correct tax type based on EBM VAT status
    final ebm = await ProxyService.strategy.ebm(branchId: branchId);
    final boxBhfId = await ProxyService.box.bhfId();
    final resolvedBhfId = _coerceBhfId(boxBhfId, ebm?.bhfId, null);
    final isVatEnabled = ebm?.vatEnabled ?? false;
    // Prefer the in-progress product title (mobile) over persisted TEMP_PRODUCT name.
    final productTitle =
        (kProductName != null && kProductName!.trim().isNotEmpty)
        ? kProductName!.trim()
        : product.name;
    final variantRowName =
        (variantDisplayName != null && variantDisplayName.trim().isNotEmpty)
        ? variantDisplayName.trim()
        : productTitle;
    final variant = Variant(
      name: variantRowName,
      itemNm: variantRowName,
      retailPrice: retailPrice,
      supplyPrice: supplyPrice,
      prc: retailPrice,
      regrNm: productTitle,
      qty: 0,
      dcRt: 0,
      itemTyCd: _selectedItemTyCd ?? itemTyCd,
      pkgUnitCd: "NT",
      // bcd is the manufacturer's barcode. The SKU is the shop's own code,
      // assigned when the product is saved (never copied from the barcode).
      bcd: barCode,
      productId: product.id,
      color: currentColor,
      unit: 'Per Item',
      productName: productTitle,
      branchId: branchId,
      taxName: isVatEnabled ? "B" : "D",
      taxTyCd: isVatEnabled
          ? "B"
          : "D", // Set correct tax type based on EBM VAT status
      lastTouched: DateTime.now().toUtc(),
      // Add missing RRA fields
      // itemClsCd: Default to "5020230602" (Beverages) as per product_mixin.dart
      itemClsCd: "5020230602",
      qtyUnitCd: "U", // Quantity Unit Code (Units)
      useYn: "N", // Default as per product_mixin
      orgnNatCd: "RW", // Origin National Code (Rwanda)
      // regrId: Random 5-digit number as per product_mixin
      regrId: randomNumber().toString().padLeft(5, '0').substring(0, 5),
      modrNm: variantRowName,
      isrcAplcbYn: "N", // Insurance Applicable Yes/No
      tin: ebm?.tinNumber ?? -1,
      bhfId: resolvedBhfId,
    );
    final stock = Stock(
      currentStock: 0,
      branchId: branchId,
      initialStock: 0,
      rsdQty: 0,
      lowStock: lowStock ?? 0.0,
      tin: ebm?.tinNumber ?? -1,
      value: 0 * retailPrice,
      ebmSynced: false,
      active: false,
      showLowStockAlert: true,
      bhfId: resolvedBhfId,
    );
    variant.stock = stock;
    variant.stockId = stock.id;

    scannedVariants.add(variant);

    notifyListeners();
  }

  Future<Product?> createProduct({
    required String name,
    required bool createItemCode,
  }) async {
    String businessId = ProxyService.box.getBusinessId()!;
    String branchId = ProxyService.box.getBranchId()!;
    final ebm = await ProxyService.strategy.ebm(branchId: branchId);
    final bhfid = _coerceBhfId(
      await ProxyService.box.bhfId(),
      ebm?.bhfId,
      null,
    );
    final tin = ebm?.tinNumber;
    return await ProxyService.strategy.createProduct(
      skipRRaCall: false,
      createItemCode: false,
      tinNumber: tin ?? -1,
      bhFId: bhfid,
      businessId: businessId,
      branchId: branchId,
      product: Product(
        name: name,
        color: COLOR,
        businessId: businessId,
        branchId: branchId,
        lastTouched: DateTime.now().toUtc(),
      ),
      skipRegularVariant: true,
    );
  }

  void removeVariant({required String id}) {
    // Find the index of the variant with the specified id
    int index = scannedVariants.indexWhere((variant) => variant.id == id);

    if (index != -1) {
      // If the variant is found, remove it from the list
      Variant matchedVariant = scannedVariants[index];
      try {
        ProxyService.strategy.flipperDelete(
          id: matchedVariant.id,
          endPoint: 'variant',
          flipperHttpClient: ProxyService.http,
        );
      } catch (e) {}
      scannedVariants.removeAt(index);
      notifyListeners();
    }
  }

  setRetailPrice({required String price}) {
    try {
      retailPrice = double.parse(price);
    } catch (e) {}
    notifyListeners();
  }

  setSupplyPrice({required String price}) {
    try {
      supplyPrice = double.parse(price);
    } catch (e) {}
    notifyListeners();
  }

  /// A service (`itemTyCd == "3"`) carries no stock.
  static bool isServiceVariant(Variant variant) =>
      isServiceItemType(variant.itemTyCd);

  /// Applies the product's item type to every variant in the editor. Choosing
  /// a service clears any stock already typed in, so none is shown or saved.
  void setProductType(String itemTyCd) {
    _selectedItemTyCd = itemTyCd;
    for (final variant in scannedVariants) {
      variant.itemTyCd = itemTyCd;
      if (!isServiceItemType(itemTyCd)) continue;
      variant.qty = 0;
      variant.rsdQty = 0;
      final stock = variant.stock;
      if (stock != null) {
        stock.currentStock = 0;
        stock.rsdQty = 0;
        stock.value = 0;
      }
      _pendingStockQty.remove(variant.id);
    }
    notifyListeners();
  }

  /// Absolute stock quantities the operator set in this editor session, by variant
  /// id — deferred until **Save product** (see [flushPendingStockQuantities]).
  final Map<String, double> _pendingStockQty = {};

  /// Persists an operator-set quantity through [updateStock] and returns the
  /// on-hand quantity that resulted.
  ///
  /// A plain variant/stock document upsert only writes the `currentStock`
  /// register, while readers (POS tiles, product rows, the editor itself) prefer
  /// the Capella `currentStockMilli` COUNTER — so a register-only write leaves
  /// every list showing the old number.
  ///
  /// With a loaded baseline the write is the change from what the operator saw,
  /// so a sale made on another till while this editor was open is kept and the
  /// result can differ from [quantity]. Callers that tell RRA or compute a value
  /// must use the returned quantity, not the typed one. Without a loaded
  /// baseline the write is absolute and the result is [quantity].
  Future<double> _persistStockQuantity(Variant variant, double quantity) async {
    final stockId = variant.stockId;
    if (stockId == null ||
        stockId.isEmpty ||
        isServiceItemType(variant.itemTyCd)) {
      return quantity;
    }
    final observed = _observedStock[variant.id];
    final price = variant.retailPrice ?? 0.0;
    final strategy = ProxyService.strategy;
    await strategy.updateStock(
      stockId: stockId,
      currentStock: quantity,
      rsdQty: quantity,
      value: quantity * price,
      lastTouched: DateTime.now().toUtc(),
      observedQty: observed,
    );
    var resulting = quantity;
    if (observed != null) {
      try {
        final fresh = await strategy.getStockById(id: stockId);
        final onHand = fresh?.currentStock;
        if (onHand != null && (onHand - quantity).abs() > 1e-9) {
          resulting = onHand;
          // The value written above was priced at the typed quantity.
          await strategy.updateStock(
            stockId: stockId,
            value: resulting * price,
          );
        }
      } catch (e) {
        talker.warning('Stock re-read after save failed for $stockId: $e');
      }
    }
    // Saved: the operator now sees this quantity (zero included), so a later
    // save in this session is a change from it.
    _observedStock[variant.id] = quantity;
    _stockOnRecord[variant.id] = resulting;
    return resulting;
  }

  /// Writes quantities captured with `persistToBackend: false` (Add/Edit variant
  /// sheet) once the variants exist with a stock row. Call after the save loop.
  Future<void> flushPendingStockQuantities() async {
    if (_pendingStockQty.isEmpty) return;
    final pending = Map<String, double>.from(_pendingStockQty);
    _pendingStockQty.clear();
    for (final entry in pending.entries) {
      final index = scannedVariants.indexWhere((v) => v.id == entry.key);
      if (index == -1) continue;
      try {
        await _persistStockQuantity(scannedVariants[index], entry.value);
      } catch (e) {
        talker.warning('Failed to flush stock qty for ${entry.key}: $e');
      }
    }
  }

  /// Updates quantity on the in-memory scanned variant (and linked [Stock] if any).
  ///
  /// When [persistToBackend] is false (e.g. Add variant sheet before **Save product**),
  /// only local state is updated; persistence runs with the normal save flow.
  Future<void> updateVariantQuantity(
    String id,
    double newQuantity, {
    bool persistToBackend = true,
    double? lowStock,
  }) async {
    try {
      // Find the variant with the specified id
      int index = scannedVariants.indexWhere((variant) => variant.id == id);

      if (index != -1) {
        // Update the existing variant and stock directly
        final scannedVariant = scannedVariants[index];
        // Services carry no stock, whoever asks.
        if (isServiceVariant(scannedVariant)) newQuantity = 0;
        scannedVariant.qty = newQuantity;
        scannedVariant.lastTouched = DateTime.now().toUtc();

        // A variant without a Stock row would silently drop the edit: the UI
        // reads `stock.currentStock`, and persistence is keyed on `stockId`.
        if (scannedVariant.stock == null &&
            !isServiceItemType(scannedVariant.itemTyCd)) {
          // Keep the variant's existing stockId when it has one: a fresh uuid here
          // orphans the real stock row (the variant may simply have been loaded
          // without its stock hydrated) and the qty write then targets nothing.
          final existingStockId = scannedVariant.stockId?.trim();
          final stock = Stock(
            id: (existingStockId != null && existingStockId.isNotEmpty)
                ? existingStockId
                : null,
            branchId: scannedVariant.branchId,
            currentStock: newQuantity,
            rsdQty: newQuantity,
            initialStock: newQuantity,
            lowStock: lowStock ?? 0.0,
            value: newQuantity * (scannedVariant.retailPrice ?? 0.0),
            lastTouched: DateTime.now().toUtc(),
            ebmSynced: false,
          );
          scannedVariant.stock = stock;
          scannedVariant.stockId = stock.id;
        }

        if (scannedVariant.stock != null) {
          scannedVariant.stock!.currentStock = newQuantity;
          scannedVariant.stock!.rsdQty = newQuantity;
          scannedVariant.stock!.value =
              newQuantity * (scannedVariant.retailPrice ?? 0.0);
          scannedVariant.stock!.lastTouched = DateTime.now().toUtc();
          if (lowStock != null) {
            scannedVariant.stock!.lowStock = lowStock;
          }
        }

        // Notify listeners immediately to update UI
        notifyListeners();

        if (persistToBackend) {
          try {
            // Local stock first: the quantity RRA's master must carry is the
            // on-hand that resulted (a delta write keeps sales made meanwhile),
            // not the number that was typed.
            var resultingQty = newQuantity;
            if (scannedVariant.stockId != null) {
              await ProxyService.strategy.updateVariant(
                updatables: [scannedVariant],
              );
              // Register-only writes leave the milli COUNTER (what the lists read)
              // on the old value — set the quantity through updateStock as well.
              resultingQty = await _persistStockQuantity(
                scannedVariant,
                newQuantity,
              );
            }
            // Only sync master for items already registered with RRA (saveItems).
            // New variants get the full saveItems → saveStockItems → saveStockMaster
            // sequence from addVariant; calling saveStockMaster alone breaks RRA order.
            if (scannedVariant.ebmSynced == true) {
              await StockIOUtil.saveStockMaster(
                variant: scannedVariant,
                stockMasterQty: resultingQty,
              );
            }
          } catch (e) {
            talker.warning(
              "Failed to persist stock update (expected for new variants): $e",
            );
            _pendingStockQty[scannedVariant.id] = newQuantity;
          }
        } else {
          _pendingStockQty[scannedVariant.id] = newQuantity;
        }
      } else {
        // Handle the exception if the variant is not found
        print('Variant with ID $id not found');
        talker.error('Variant with ID $id not found');
      }
    } catch (e) {
      // Handle the exception if the variant is not found
      print('Variant with ID $id has error while updating it');
      talker.error(e);
    }
  }

  Future<void> deleteAllVariants() async {
    // Assuming that each variant has a unique ID
    for (var variant in scannedVariants) {
      await ProxyService.strategy.flipperDelete(
        id: variant.id,
        endPoint: 'variant',
        flipperHttpClient: ProxyService.http,
      );
    }

    scannedVariants.clear();
    notifyListeners();
  }

  void updateVariantUnit(String id, String? selectedUnit) {
    try {
      // Find the variant with the specified id
      Variant variant = scannedVariants.firstWhere(
        (variant) => variant.id == id,
      );

      // If the variant is found, update its unit

      ProxyService.strategy.updateVariant(
        updatables: [variant],
        unit: selectedUnit ?? 'Per Item',
        variantId: id,
      );
      notifyListeners();
    } catch (e) {
      // Handle the exception if the variant is not found
      print('Variant with ID $id has error while updating it');
      talker.error(e);
    }
  }

  Future<void> bulkUpdateVariants(
    bool editmode, {
    required String color,
    required String selectedProductType,
    Map<String, String>? rates,

    /// Written to every variant; null keeps each variant's own price.
    double? newRetailPrice,

    /// Written to every variant; null keeps each variant's own cost.
    double? newSupplyPrice,
    Map<String, String>? dates,
    required String productName,
    Function(List<Variant>)? onCompleteCallback,

    /// Moves every variant to this category; null keeps each variant's own
    /// (Uncategorized only for a variant that has none).
    String? categoryId,

    /// The product's business, for SKUs of variants added while editing.
    String? businessId,
  }) async {
    if (editmode) {
      try {
        final branchId = ProxyService.box.getBranchId()!;
        final pickedCategoryId = (categoryId ?? '').isEmpty ? null : categoryId;
        String? uncategorizedId;
        Future<String> uncategorized() async => uncategorizedId ??=
            (await ProxyService.strategy.ensureUncategorizedCategory(
              branchId: branchId,
            )).id;
        String? ownCategory(Variant v) =>
            (v.categoryId ?? '').isEmpty ? null : v.categoryId;
        // The category new SKUs take their prefix from.
        final skuCategoryId =
            pickedCategoryId ??
            scannedVariants.map(ownCategory).whereType<String>().firstOrNull ??
            await uncategorized();

        final boxBhfId = await ProxyService.box.bhfId();

        // A variant added while editing has no SKU yet. Local only (reserved
        // block, local Ditto): saving never waits for the network.
        await fillMissingVariantSkus(
          scannedVariants,
          otherSkus: await _savedSiblingSkus(branchId),
          assign: (siblings) async => (businessId ?? '').isEmpty
              ? const SkuAssignment.pending()
              : assignVariantSku(
                  businessId: businessId!,
                  siblingSkus: siblings,
                  categoryId: skuCategoryId,
                ),
        );

        // Memoised across the whole loop. Declaring [ebmCache] inside the loop
        // reset it on every iteration, so a save issued one EBM lookup per
        // variant even though the row is branch-scoped and identical each time.
        Ebm? ebmCache;
        Future<Ebm?> loadEbm() async {
          ebmCache ??= await ProxyService.strategy.ebm(branchId: branchId);
          return ebmCache;
        }

        RraSilence? rraSilence;
        for (var variant in scannedVariants) {
          // Update expiration date if available
          if (dates != null && dates.containsKey(variant.id)) {
            try {
              variant.expirationDate = DateFormat(
                'yyyy-MM-dd',
              ).parse(dates[variant.id]!);
            } catch (e) {
              talker.error('Error parsing expiration date: $e');
            }
          }

          // Update discount rate from discount controller if available
          if (_discountControllers.containsKey(variant.id)) {
            final discountText = _discountControllers[variant.id]!.text;
            if (discountText.isNotEmpty) {
              try {
                final discount = int.parse(discountText);
                variant.dcRt = discount.toDouble();
              } catch (e) {
                talker.error('Error parsing discount: $e');
              }
            }
          }
          // Populate missing RRA fields if they are null
          if (variant.itemClsCd == null || variant.itemClsCd!.isEmpty) {
            variant.itemClsCd = "5020230602";
          }
          if (variant.qtyUnitCd == null || variant.qtyUnitCd!.isEmpty) {
            variant.qtyUnitCd = "U";
          }
          if (variant.useYn == null || variant.useYn!.isEmpty) {
            variant.useYn = "N";
          }
          if (variant.orgnNatCd == null || variant.orgnNatCd!.isEmpty) {
            variant.orgnNatCd = "RW";
          }
          if (variant.regrId == null || variant.regrId!.isEmpty) {
            variant.regrId = randomNumber()
                .toString()
                .padLeft(5, '0')
                .substring(0, 5);
          }
          if (variant.isrcAplcbYn == null || variant.isrcAplcbYn!.isEmpty) {
            variant.isrcAplcbYn = "N";
          }
          if (variant.tin == null ||
              variant.tin == -1 ||
              variant.tin.toString().length != 9) {
            variant.tin = (await loadEbm())?.tinNumber ?? -1;
          }
          if (variant.modrNm == null || variant.modrNm!.isEmpty) {
            variant.modrNm = variant.name.isNotEmpty
                ? variant.name
                : productName;
          }
          if (variant.itemCd == null || variant.itemCd!.isEmpty) {
            variant.itemCd = await ProxyService.strategy.itemCode(
              countryCode: "RW",
              productType: "2",
              packagingUnit: "CT",
              quantityUnit: "U",
              branchId: branchId,
            );
          }
          variant.bhfId = _coerceBhfId(
            boxBhfId,
            (await loadEbm())?.bhfId,
            variant.bhfId,
          );

          variant.itemNm = _coerceItemNm(variant, productTitle: productName);

          if (newRetailPrice != null) {
            variant.retailPrice = newRetailPrice;
            variant.prc = newRetailPrice;
            variant.dftPrc = newRetailPrice;
          }
          if (isServiceItemType(selectedProductType)) {
            variant.itemTyCd = "3";
            variant.qty = 0;
            variant.rsdQty = 0;
            variant.stock?.currentStock = 0;
            variant.stock?.rsdQty = 0;
          }
          if (newSupplyPrice != null) {
            variant.supplyPrice = newSupplyPrice;
          }

          await ProxyService.strategy.updateVariant(
            updatables: [variant],
            color: color,
            dcRt: variant.dcRt,
            categoryId:
                pickedCategoryId ??
                ownCategory(variant) ??
                await uncategorized(),
            selectedProductType: selectedProductType,
            productName: productName.isEmpty ? null : productName,
            expirationDate: variant.expirationDate,
            newRetailPrice: newRetailPrice,
            rates: rates,
            dates: dates,
            supplyPrice: newSupplyPrice,
            updateIo: false,
          );
          // RRA not answering still saved the variant: save the rest too.
          final silent = await rraNotAnsweringOf(
            () => ProxyService.strategy.addVariant(
              variations: [variant],
              branchId: branchId,
              skipRRaCall: variant.ebmSynced == true,
              operation: 'edit',
            ),
          );
          rraSilence ??= silent;
        }

        // Quantities typed in the variant sheet were held back until the stock
        // rows existed; write them (COUNTER + register) now.
        await flushPendingStockQuantities();

        // Call the onCompleteCallback if provided
        if (onCompleteCallback != null) {
          onCompleteCallback(scannedVariants);
        }
        rethrowRraSilence(rraSilence);
      } catch (e) {
        talker.error(e);
        rethrow;
      }
    }
  }

  /// SKUs of the saved variants of the product being edited (local Ditto).
  Future<List<String>> _savedSiblingSkus(String branchId) async {
    final productIds = {
      for (final v in scannedVariants)
        if ((v.productId ?? '').isNotEmpty) v.productId!,
    };
    return [
      for (final productId in productIds)
        ...await productVariantSkus(productId: productId, branchId: branchId),
    ];
  }

  void updateDateController(String id, DateTime date) {
    if (_dateControllers.containsKey(id)) {
      _dateControllers[id]!.text = DateFormat('yyyy-MM-dd').format(date);
      // Update the variant's expiration date
      scannedVariants.forEach((variant) {
        if (variant.id == id) {
          variant.expirationDate = date;
        }
      });
      notifyListeners();
    }
  }
}
