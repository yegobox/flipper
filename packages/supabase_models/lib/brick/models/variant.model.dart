import 'package:brick_offline_first_with_supabase/brick_offline_first_with_supabase.dart';
import 'package:brick_sqlite/brick_sqlite.dart';
import 'package:brick_supabase/brick_supabase.dart';
import 'package:flipper_services/proxy.dart';
import 'package:supabase_models/brick/models/stock.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:uuid/uuid.dart';
import 'package:supabase_models/sync/ditto_sync_adapter.dart';
import 'package:supabase_models/sync/ditto_sync_coordinator.dart';
import 'package:supabase_models/sync/ditto_sync_generated.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:brick_ditto/ditto_sync_adapter.dart';
import 'package:flutter/foundation.dart' hide Category;

part 'variant.model.ditto_sync_adapter.g.dart';

/// The only values [Variant.rraRegState] may hold, exact and case-sensitive.
/// Supabase check `variants_rra_reg_state_check` rejects anything else, and
/// data-connector then stops syncing that variant. Every writer uses these.
abstract final class RraRegState {
  /// Registration started; `saveItems` has not been accepted yet.
  static const pending = 'pending';

  /// RRA accepted `saveItems`; the opening stock-in and master are still due.
  static const itemSaved = 'itemSaved';

  /// Item, opening stock-in and stock master all accepted.
  static const done = 'done';

  static const values = {pending, itemSaved, done};
}

@ConnectOfflineFirstWithSupabase(
  supabaseConfig: SupabaseSerializable(tableName: 'variants'),
)
@DittoAdapter(
  'variants',
  syncDirection: SyncDirection.sendOnly,
)
class Variant extends OfflineFirstWithSupabaseModel {
  @Supabase(unique: true)
  @Sqlite(index: true, unique: true)
  String id;

  @Supabase(foreignKey: 'purchase_id') // This links to Purchase.id
  String? purchaseId;

  Stock? stock;
  @DittoBackupLink(model: Stock)
  String? stockId;

  @Sqlite(defaultValue: "18.0", columnType: Column.num)
  @Supabase(defaultValue: "18.0")
  num? taxPercentage;
  String name;
  String? color;

  /// The shop's own code for this item (`BEV-00042`), unique within the
  /// business and shared by the item's copies at every branch. Never the
  /// barcode ([bcd]) nor the RRA code ([itemCd]). See `flipper_models/lib/sku`.
  String? sku;

  /// Saved while this device had no SKU numbers left (offline). data-connector
  /// assigns the SKU on sync and clears the flag. Ditto-only.
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  bool? skuPending;

  /// The SKU is used by a different item in the business; the item list shows
  /// it under "Needs attention". Set by data-connector. Ditto-only.
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  bool? skuConflict;

  String? productId;
  String? unit;
  String? productName;
  String? categoryId; // Reference to the category
  String? categoryName; // Name of the category

  /// Local/remote rows may have NULL branch_id; Brick's default `as String` throws on deserialize.
  @Sqlite(
    fromGenerator:
        "data['branch_id'] == null ? '' : data['branch_id'].toString()",
  )
  @Supabase(
    fromGenerator:
        "data['branch_id'] == null ? '' : data['branch_id'].toString()",
  )
  String branchId;

  String? taxName;

  // add RRA fields
  int? itemSeq;
  String? isrccCd;
  String? isrccNm;
  int? isrcRt;
  int? isrcAmt;
  String? taxTyCd;
  String? bcd;
  String? itemClsCd;
  String? itemTyCd;
  String? itemStdNm;
  String? orgnNatCd;
  int? pkg;
  String? itemCd;

  String? pkgUnitCd;
  String? qtyUnitCd;
  String? itemNm;

  double? prc;
  double? splyAmt;
  int? tin;
  String? bhfId;
  double? dftPrc;
  String? addInfo;
  @Sqlite(name: 'image_url')
  @Supabase(name: 'image_url')
  String? imageUrl;
  String? isrcAplcbYn;
  String? useYn;
  String? regrId;
  String? regrNm;
  String? modrId;
  String? modrNm;

  DateTime? lastTouched;
  double? supplyPrice;
  double? retailPrice;
  String? spplrItemClsCd;
  String? spplrItemCd;
  String? spplrItemNm;
  bool? ebmSynced;

  double? dcRt;
  DateTime? expirationDate;

  /// only a placeholder for capturing stock quantity for this variant,
  /// since when capturing qty we only have variant and not stock.

  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  double? qty;
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  double? rsdQty;

  /// add more field to support importing

  int? totWt;
  int? netWt;
  String? spplrNm;
  String? agntNm;
  num? invcFcurAmt;
  String? invcFcurCd;
  double? invcFcurExcrt;
  String? exptNatCd;
  String? dclNo;
  String? taskCd;
  String? dclDe;
  String? hsCd;
  @Sqlite(name: 'impt_item_stts_cd')
  @Supabase(name: 'impt_item_stts_cd')
  String? imptItemSttsCd;

  // helper fields
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  String? barCode;
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  String? bcdU;
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  double? quantity;
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  String? category;

  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  final double? dcAmt;

  final double? taxblAmt;

  final double? taxAmt;

  final double? totAmt;

  String? pchsSttsCd;
  String? propertyTyCd;
  String? roomTypeCd;
  String? ttCatCd;

  @Sqlite(name: 'is_fuel_managed', defaultValue: "false")
  @Supabase(name: 'is_fuel_managed', defaultValue: "false")
  bool? isFuelManaged;

  /// Moving weighted-average unit cost (IAS 2).
  ///
  /// Distinct from [supplyPrice], which keeps meaning "the last price paid"
  /// and still feeds the RRA/EBM payloads. Only this field is a costing basis.
  ///
  /// Null means "never seeded": the variant has not received stock since
  /// average costing shipped, so readers fall back to [supplyPrice] and get
  /// exactly the behaviour they had before. Do NOT coerce it to 0.0 — zero is
  /// indistinguishable from "free", and would book sales at no cost.
  @Sqlite(name: 'avg_cost')
  @Supabase(name: 'avg_cost')
  double? avgCost;

  /// `seeded` (opening basis taken from [supplyPrice]) or `receipt` (earned
  /// from real receipts). Lets an auditor tell an estimate from a measurement.
  @Sqlite(name: 'avg_cost_source')
  @Supabase(name: 'avg_cost_source')
  String? avgCostSource;

  /// Idempotency key of the last receipt blended into [avgCost].
  ///
  /// [avgCost] is a register (last-writer-wins), unlike the quantity COUNTER,
  /// so a retried receipt would silently blend twice and there would be no
  /// conflict to notice. Retries are real here: the server guards approval
  /// with `already_processed` and the client polls for the result.
  @Sqlite(name: 'last_avg_cost_receipt_ref')
  @Supabase(name: 'last_avg_cost_receipt_ref')
  String? lastAvgCostReceiptRef;

  @Sqlite(name: 'rrp')
  @Supabase(name: 'rrp')
  double? rrp;

  @Sqlite(name: 'rrp_effective_dt')
  @Supabase(name: 'rrp_effective_dt')
  DateTime? rrpEffectiveDt;

  // end of fields to ignore
  @Sqlite(defaultValue: "false")
  @Supabase(defaultValue: "false")
  bool? isShared;

  @Sqlite(defaultValue: "false")
  @Supabase(defaultValue: "false")
  bool? assigned;

  @Sqlite(defaultValue: "true")
  @Supabase(defaultValue: "true")
  bool? stockSynchronized;

  /// How far RRA registration got: one of [RraRegState.values].
  /// Null = registered before 2027-01 (never re-registered). Ditto-only;
  /// written only by targeted Ditto UPDATEs, never through [toFlipperJson].
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  String? rraRegState;

  /// Opening quantity taken when registration started (the 06 stock-in).
  /// Ditto-only.
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  double? rraOpeningQty;

  /// SAR number of the latest opening stock-in attempt, for support and
  /// tracing. Ditto-only.
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  int? rraSarNo;

  Variant({
    String? id,
    this.pchsSttsCd,
    this.propertyTyCd,
    this.roomTypeCd,
    this.ttCatCd,
    bool? isFuelManaged,
    this.avgCost,
    this.avgCostSource,
    this.lastAvgCostReceiptRef,
    this.rrp,
    this.rrpEffectiveDt,
    this.purchaseId,
    bool? isShared,
    this.qty,
    this.rsdQty,
    this.stock,
    this.stockId,
    required this.name,
    this.color,
    this.sku,
    this.skuPending,
    this.skuConflict,
    this.productId,
    this.unit,
    this.productName,
    this.categoryId,
    this.categoryName,
    required this.branchId,
    this.taxName,
    this.taxPercentage,
    this.itemSeq,
    this.isrccCd,
    this.isrccNm,
    this.isrcRt,
    this.isrcAmt,
    this.taxTyCd,
    this.bcd,
    this.itemClsCd,
    this.itemTyCd,
    this.itemStdNm,
    this.orgnNatCd,
    this.pkg,
    this.itemCd,
    this.pkgUnitCd,
    this.qtyUnitCd,
    this.itemNm,
    this.prc,
    this.splyAmt,
    this.tin,
    this.bhfId,
    this.dftPrc,
    this.addInfo,
    this.imageUrl,
    this.isrcAplcbYn,
    this.useYn,
    this.regrId,
    this.regrNm,
    String? modrId,
    this.modrNm,
    this.lastTouched,
    this.supplyPrice,
    this.retailPrice,
    this.spplrItemClsCd,
    this.spplrItemCd,
    this.spplrItemNm,
    this.ebmSynced,
    this.dcRt,
    this.expirationDate,
    this.totWt,
    this.netWt,
    this.spplrNm,
    this.agntNm,
    this.invcFcurAmt,
    this.invcFcurCd,
    this.invcFcurExcrt,
    this.exptNatCd,
    this.dclNo,
    this.taskCd,
    this.dclDe,
    this.hsCd,
    this.imptItemSttsCd,
    this.barCode,
    this.bcdU,
    this.quantity,
    this.category,
    this.totAmt,
    this.taxblAmt,
    this.taxAmt,
    bool? assigned,
    this.stockSynchronized,
    this.rraRegState,
    this.rraOpeningQty,
    this.rraSarNo,
    this.dcAmt = 0.0,
  })  : id = id ?? const Uuid().v4(),
        assigned = assigned ?? false,
        isShared = isShared ?? false,
        isFuelManaged = isFuelManaged ?? false,
        modrId = modrId ?? const Uuid().v4().substring(0, 5);

  /// fromJson method
  factory Variant.fromJson(Map<String, dynamic> json) {
    try {
      // Parse safely with type checks and default values
      T parseOrDefault<T>(dynamic value, T defaultValue) {
        if (value == null) return defaultValue;
        if (value is T) return value;
        return defaultValue;
      }

      // Helper function to parse numbers that might come as strings
      num? parseNum(dynamic value) {
        if (value == null) return null;
        if (value is num) return value;
        if (value is String) {
          return num.tryParse(value);
        }
        return null;
      }

      /// Ditto/SQLite rows often use snake_case; API/JSON uses camelCase.
      String? optionalString(dynamic value) {
        if (value == null) return null;
        final s = value is String ? value : value.toString();
        return s.isEmpty ? null : s;
      }

      // Prefer real stockId from the document. Never invent a UUID when missing —
      // a random id makes Capella getStockById return a zero placeholder and
      // falsely report out-of-stock on transfer/sale while qty still displays.
      final stockId = optionalString(json['stockId'] ?? json['stock_id']);
      final qtyValue = (parseNum(json['qty']) ?? 0.0).toDouble();
      // Prefer document branchId — box can be briefly null during PIN user switch.
      // Match Brick fromGenerator: null → ''.
      final branchId = optionalString(json['branchId'] ?? json['branch_id']) ??
          ProxyService.box.getBranchId() ??
          '';
      Stock? stock;
      if (stockId != null) {
        stock = Stock(
          id: stockId,
          lastTouched: DateTime.now().toUtc(),
          rsdQty: qtyValue,
          initialStock: qtyValue,
          branchId: branchId,
          currentStock: qtyValue,
        );
      } else if (qtyValue > 0 && branchId.isNotEmpty) {
        // Display-only placeholder until a real stock row is attached.
        stock = Stock(
          id: '',
          lastTouched: DateTime.now().toUtc(),
          rsdQty: qtyValue,
          initialStock: qtyValue,
          branchId: branchId,
          currentStock: qtyValue,
        );
      }

      return Variant(
        stock: stock,
        branchId: branchId,
        stockId: stockId,
        id: parseOrDefault<String>(json['id'], const Uuid().v4()),
        name: parseOrDefault<String>(json['name'], ''),
        color: parseOrDefault<String?>(json['color'], null),
        sku: parseOrDefault<String?>(json['sku'], null),
        skuPending: json['skuPending'] == true,
        skuConflict: json['skuConflict'] == true,
        productId: parseOrDefault<String?>(json['productId'], null),
        unit: parseOrDefault<String?>(json['unit'], null),
        qty: (parseNum(json['qty']) ?? 1.0).toDouble(),
        productName: parseOrDefault<String>(json['productName'], ''),
        categoryId: parseOrDefault<String?>(json['categoryId'], null),
        categoryName: parseOrDefault<String?>(json['categoryName'], null),

        taxName: parseOrDefault<String?>(json['taxName'], null),
        taxPercentage: (parseNum(json['taxPercentage']) ?? 18.0).toDouble(),
        itemSeq: parseOrDefault<int>(json['itemSeq'], 1),
        isrccCd: parseOrDefault<String?>(json['isrccCd'], null),
        isrccNm: parseOrDefault<String?>(json['isrccNm'], null),
        isrcRt: (parseNum(json['isrcRt']) ?? 0).toInt(),
        isrcAmt: (parseNum(json['isrcAmt']) ?? 0).toInt(),
        taxTyCd: parseOrDefault<String?>(json['taxTyCd'], null),
        bcd: parseOrDefault<String?>(json['bcd'], null),
        itemClsCd: parseOrDefault<String?>(json['itemClsCd'], null),
        itemTyCd: parseOrDefault<String?>(json['itemTyCd'], null),
        itemStdNm: parseOrDefault<String?>(json['itemStdNm'], null),
        orgnNatCd: parseOrDefault<String?>(json['orgnNatCd'], null),
        pkg: (parseNum(json['pkg']) ?? 1).toInt(),
        itemCd: parseOrDefault<String?>(json['itemCd'], null),
        pkgUnitCd: parseOrDefault<String?>(json['pkgUnitCd'], null),
        qtyUnitCd: parseOrDefault<String?>(json['qtyUnitCd'], null),
        itemNm: parseOrDefault<String>(json['itemNm'], ''),
        prc: (parseNum(json['prc']) ?? 0.0).toDouble(),
        splyAmt: (parseNum(json['splyAmt']) ?? 0.0).toDouble(),
        tin: parseOrDefault<int>(json['tin'], 0),
        bhfId: parseOrDefault<String?>(json['bhfId'], null),
        dftPrc: (parseNum(json['dftPrc']) ?? 0.0).toDouble(),
        addInfo: optionalString(json['addInfo'] ?? json['add_info']),
        imageUrl: optionalString(json['imageUrl'] ?? json['image_url']),
        isrcAplcbYn: parseOrDefault<String?>(json['isrcAplcbYn'], null),
        useYn: parseOrDefault<String?>(json['useYn'], null),
        regrId: parseOrDefault<String?>(json['regrId'], null),
        regrNm: parseOrDefault<String?>(json['regrNm'], null),
        modrId: parseOrDefault<String?>(json['modrId'], null),
        modrNm: parseOrDefault<String?>(json['modrNm'], null),
        lastTouched: (json['lastTouched'] != null)
            ? DateTime.tryParse(json['lastTouched'] as String)
            : null,
        supplyPrice: (parseNum(json['supplyPrice']) ?? 0.0).toDouble(),
        retailPrice: (parseNum(json['retailPrice']) ?? 0.0).toDouble(),
        spplrItemClsCd: parseOrDefault<String?>(json['spplrItemClsCd'], null),
        spplrItemCd: parseOrDefault<String?>(json['spplrItemCd'], null),
        spplrItemNm: parseOrDefault<String?>(json['spplrItemNm'], null),
        ebmSynced: parseOrDefault<bool>(json['ebmSynced'], false),
        dcRt: (parseNum(json['dcRt']) ?? 0.0).toDouble(),
        propertyTyCd: parseOrDefault<String?>(json['propertyTyCd'], null),
        roomTypeCd: parseOrDefault<String?>(json['roomTypeCd'], null),
        ttCatCd: parseOrDefault<String?>(json['ttCatCd'], null),
        isFuelManaged: parseOrDefault<bool>(json['isFuelManaged'], false),
        // No `?? 0.0` on purpose: null must survive the round trip, or every
        // variant would look "seeded at zero" and re-seed on every receipt.
        avgCost: (parseNum(json['avgCost']) ?? parseNum(json['avg_cost']))
            ?.toDouble(),
        avgCostSource:
            (json['avgCostSource'] ?? json['avg_cost_source']) as String?,
        lastAvgCostReceiptRef: (json['lastAvgCostReceiptRef'] ??
            json['last_avg_cost_receipt_ref']) as String?,
        rrp: (parseNum(json['rrp']) ?? parseNum(json['RRP']))?.toDouble(),
        rrpEffectiveDt: (json['rrpEffectiveDt'] != null)
            ? DateTime.tryParse(json['rrpEffectiveDt'] as String)
            : null,
        expirationDate: (json['expirationDate'] != null)
            ? DateTime.tryParse(json['expirationDate'] as String)
            : null,
        totWt: (parseNum(json['totWt']) ?? 0).toInt(),
        netWt: (parseNum(json['netWt']) ?? 0).toInt(),
        spplrNm: parseOrDefault<String?>(json['spplrNm'], null),
        agntNm: parseOrDefault<String?>(json['agntNm'], null),
        invcFcurAmt: parseNum(json['invcFcurAmt']) ?? 0.0,
        invcFcurCd: parseOrDefault<String?>(json['invcFcurCd'], null),
        invcFcurExcrt: (parseNum(json['invcFcurExcrt']) ?? 0.0).toDouble(),
        exptNatCd: parseOrDefault<String?>(json['exptNatCd'], null),
        dclNo: parseOrDefault<String?>(json['dclNo'], null),
        taskCd: parseOrDefault<String?>(json['taskCd'], null),
        dclDe: parseOrDefault<String?>(json['dclDe'], null),
        hsCd: parseOrDefault<String?>(json['hsCd'], null),

        /// because rra api in reponse return imptItemsttsCd yet when they request data
        /// they want imptItemSttsCd when receiving data we use imptItemsttsCd not imptItemSttsCd
        imptItemSttsCd: parseOrDefault<String?>(json['imptItemsttsCd'], null),
        barCode: parseOrDefault<String?>(json['barCode'], null),
        bcdU: parseOrDefault<String?>(json['bcdU'], null),
        quantity: (parseNum(json['quantity']) ?? 0.0).toDouble(),
        category: parseOrDefault<String?>(json['category'], null),
        totAmt: (parseNum(json['totAmt']) ?? 0.0).toDouble(),
        taxblAmt: (parseNum(json['taxblAmt']) ?? 0.0).toDouble(),
        taxAmt: (parseNum(json['taxAmt']) ?? 0.0).toDouble(),
        dcAmt: (parseNum(json['dcAmt']) ?? 0.0).toDouble(),
        rraRegState:
            optionalString(json['rraRegState'] ?? json['rra_reg_state']),
        // Ditto returns whole numbers as doubles: never `as int`.
        rraOpeningQty: (parseNum(json['rraOpeningQty']) ??
                parseNum(json['rra_opening_qty']))
            ?.toDouble(),
        rraSarNo: (parseNum(json['rraSarNo']) ?? parseNum(json['rra_sar_no']))
            ?.toInt(),
      );
    } catch (e, s) {
      debugPrint('Error parsing Variant JSON: $e');
      debugPrint('$s');
      throw FormatException('Failed to parse Variant JSON: $e');
    }
  }

  // toJson() method
  //
  // Never add rraRegState / rraOpeningQty / rraSarNo here. This map is the RRA
  // payload (saveItems, saveStockMaster, purchases, imports) and the full
  // document of `INSERT … ON ID CONFLICT DO UPDATE` writes, so a stale copy
  // would clobber the registration state. They are written only by targeted
  // Ditto UPDATEs.
  Map<String, dynamic> toFlipperJson() {
    return {
      '_id': id,
      'id': id,
      'name': name,
      'color': color,
      'sku': sku,
      // Only when known: a variant read from Brick has neither, and writing
      // false would clear a flag another device or data-connector set.
      if (skuPending != null) 'skuPending': skuPending,
      if (skuConflict != null) 'skuConflict': skuConflict,
      'productId': productId,
      'unit': unit,
      'productName': productName,
      'categoryId': categoryId,
      'categoryName': categoryName,
      'branchId': branchId,
      'stockId': stockId,
      'isShared': isShared,
      'pchsSttsCd': pchsSttsCd,
      'taxName': taxName,
      'taxPercentage': taxPercentage,
      'itemSeq': itemSeq,
      'isrccCd': isrccCd,
      'isrccNm': isrccNm,
      'isrcRt': isrcRt,
      'isrcAmt': isrcAmt,
      'taxTyCd': taxTyCd,
      'bcd': bcd,
      'itemClsCd': itemClsCd,
      'itemTyCd': itemTyCd,
      'itemStdNm': itemStdNm,
      'orgnNatCd': orgnNatCd,
      'pkg': pkg,
      'itemCd': itemCd,
      'pkgUnitCd': pkgUnitCd,
      'qtyUnitCd': qtyUnitCd,
      'itemNm': itemNm,
      'prc': prc,
      'splyAmt': splyAmt,
      'tin': tin,
      'bhfId': bhfId,
      'dftPrc': dftPrc,
      'addInfo': addInfo,
      'imageUrl': imageUrl,
      'isrcAplcbYn': isrcAplcbYn,
      'useYn': useYn,
      'regrId': regrId,
      'regrNm': regrNm,
      'modrId': modrId,
      'modrNm': modrNm,
      'supplyPrice': supplyPrice,
      'retailPrice': retailPrice,
      'spplrItemClsCd': spplrItemClsCd,
      'spplrItemCd': spplrItemCd,
      'spplrItemNm': spplrItemNm,
      'ebmSynced': ebmSynced,
      'dcRt': dcRt,
      'rsdQty': rsdQty,
      'totWt': totWt,
      'netWt': netWt,
      'spplrNm': spplrNm,
      'agntNm': agntNm,
      'invcFcurAmt': invcFcurAmt,
      'invcFcurCd': invcFcurCd,
      'invcFcurExcrt': invcFcurExcrt,
      'exptNatCd': exptNatCd,
      'dclNo': dclNo,
      'taskCd': taskCd,
      'dclDe': dclDe,
      'hsCd': hsCd,
      'imptItemSttsCd': imptItemSttsCd,
      'totAmt': totAmt,
      'taxblAmt': taxblAmt,
      'taxAmt': taxAmt,
      'dcAmt': dcAmt,
      "lastTouched": lastTouched?.toIso8601String(),
      'qty': qty,
      'purchaseId': purchaseId,
      'propertyTyCd': propertyTyCd,
      'roomTypeCd': roomTypeCd,
      'ttCatCd': ttCatCd,
      'isFuelManaged': isFuelManaged,
      'avgCost': avgCost,
      'avg_cost': avgCost,
      'avgCostSource': avgCostSource,
      'avg_cost_source': avgCostSource,
      'lastAvgCostReceiptRef': lastAvgCostReceiptRef,
      'last_avg_cost_receipt_ref': lastAvgCostReceiptRef,
      'rrp': rrp,
      'rrpEffectiveDt': rrpEffectiveDt?.toIso8601String(),
    };
  }

  // copyWith method
  Variant copyWith({
    String? id,
    Stock? stock,
    String? stockId,
    num? taxPercentage,
    String? name,
    String? color,
    String? sku,
    bool? skuPending,
    bool? skuConflict,
    String? rraRegState,
    double? rraOpeningQty,
    int? rraSarNo,
    String? productId,
    String? unit,
    String? productName,
    String? categoryId,
    String? categoryName,
    String? branchId,
    String? taxName,
    int? itemSeq,
    String? isrccCd,
    String? isrccNm,
    int? isrcRt,
    int? isrcAmt,
    String? taxTyCd,
    String? bcd,
    String? itemClsCd,
    String? itemTyCd,
    String? itemStdNm,
    String? orgnNatCd,
    int? pkg,
    String? itemCd,
    String? pkgUnitCd,
    String? qtyUnitCd,
    String? itemNm,
    double? prc,
    double? splyAmt,
    int? tin,
    String? bhfId,
    double? dftPrc,
    String? addInfo,
    String? imageUrl,
    String? isrcAplcbYn,
    String? useYn,
    String? regrId,
    String? regrNm,
    String? modrId,
    String? modrNm,
    DateTime? lastTouched,
    double? supplyPrice,
    double? retailPrice,
    String? spplrItemClsCd,
    String? spplrItemCd,
    String? spplrItemNm,
    bool? ebmSynced,
    double? dcRt,
    DateTime? expirationDate,
    double? qty,
    double? rsdQty,
    int? totWt,
    int? netWt,
    String? spplrNm,
    String? agntNm,
    int? invcFcurAmt,
    String? invcFcurCd,
    double? invcFcurExcrt,
    String? exptNatCd,
    String? dclNo,
    String? taskCd,
    String? dclDe,
    String? hsCd,
    String? imptItemSttsCd,
    String? barCode,
    String? bcdU,
    double? quantity,
    String? category,
    double? dcAmt,
    double? totAmt,
    double? taxblAmt,
    double? taxAmt,
    String? purchaseId,
    bool? isShared,
    bool? isFuelManaged,
    double? avgCost,
    String? avgCostSource,
    String? lastAvgCostReceiptRef,
    double? rrp,
    DateTime? rrpEffectiveDt,
  }) {
    return Variant(
      id: id ?? this.id,
      isShared: isShared ?? this.isShared,
      stock: stock ?? this.stock,
      stockId: stockId ?? this.stockId,
      taxPercentage: taxPercentage ?? this.taxPercentage,
      name: name ?? this.name,
      color: color ?? this.color,
      sku: sku ?? this.sku,
      skuPending: skuPending ?? this.skuPending,
      skuConflict: skuConflict ?? this.skuConflict,
      rraRegState: rraRegState ?? this.rraRegState,
      rraOpeningQty: rraOpeningQty ?? this.rraOpeningQty,
      rraSarNo: rraSarNo ?? this.rraSarNo,
      productId: productId ?? this.productId,
      unit: unit ?? this.unit,
      productName: productName ?? this.productName,
      categoryId: categoryId ?? this.categoryId,
      categoryName: categoryName ?? this.categoryName,
      branchId: branchId ?? this.branchId,
      taxName: taxName ?? this.taxName,
      itemSeq: itemSeq ?? this.itemSeq,
      isrccCd: isrccCd ?? this.isrccCd,
      isrccNm: isrccNm ?? this.isrccNm,
      isrcRt: isrcRt ?? this.isrcRt,
      isrcAmt: isrcAmt ?? this.isrcAmt,
      taxTyCd: taxTyCd ?? this.taxTyCd,
      bcd: bcd ?? this.bcd,
      itemClsCd: itemClsCd ?? this.itemClsCd,
      itemTyCd: itemTyCd ?? this.itemTyCd,
      itemStdNm: itemStdNm ?? this.itemStdNm,
      orgnNatCd: orgnNatCd ?? this.orgnNatCd,
      pkg: pkg ?? this.pkg,
      itemCd: itemCd ?? this.itemCd,
      pkgUnitCd: pkgUnitCd ?? this.pkgUnitCd,
      qtyUnitCd: qtyUnitCd ?? this.qtyUnitCd,
      itemNm: itemNm ?? this.itemNm,
      prc: prc ?? this.prc,
      splyAmt: splyAmt ?? this.splyAmt,
      tin: tin ?? this.tin,
      bhfId: bhfId ?? this.bhfId,
      dftPrc: dftPrc ?? this.dftPrc,
      addInfo: addInfo ?? this.addInfo,
      imageUrl: imageUrl ?? this.imageUrl,
      isrcAplcbYn: isrcAplcbYn ?? this.isrcAplcbYn,
      useYn: useYn ?? this.useYn,
      regrId: regrId ?? this.regrId,
      regrNm: regrNm ?? this.regrNm,
      modrId: modrId ?? this.modrId,
      modrNm: modrNm ?? this.modrNm,
      lastTouched: lastTouched ?? this.lastTouched,
      supplyPrice: supplyPrice ?? this.supplyPrice,
      retailPrice: retailPrice ?? this.retailPrice,
      spplrItemClsCd: spplrItemClsCd ?? this.spplrItemClsCd,
      spplrItemCd: spplrItemCd ?? this.spplrItemCd,
      spplrItemNm: spplrItemNm ?? this.spplrItemNm,
      ebmSynced: ebmSynced ?? this.ebmSynced,
      dcRt: dcRt ?? this.dcRt,
      expirationDate: expirationDate ?? this.expirationDate,
      qty: qty ?? this.qty,
      rsdQty: rsdQty ?? this.rsdQty,
      totWt: totWt ?? this.totWt,
      netWt: netWt ?? this.netWt,
      spplrNm: spplrNm ?? this.spplrNm,
      agntNm: agntNm ?? this.agntNm,
      invcFcurAmt: invcFcurAmt ?? this.invcFcurAmt,
      invcFcurCd: invcFcurCd ?? this.invcFcurCd,
      invcFcurExcrt: invcFcurExcrt ?? this.invcFcurExcrt,
      exptNatCd: exptNatCd ?? this.exptNatCd,
      dclNo: dclNo ?? this.dclNo,
      taskCd: taskCd ?? this.taskCd,
      dclDe: dclDe ?? this.dclDe,
      hsCd: hsCd ?? this.hsCd,
      imptItemSttsCd: imptItemSttsCd ?? this.imptItemSttsCd,
      barCode: barCode ?? this.barCode,
      bcdU: bcdU ?? this.bcdU,
      quantity: quantity ?? this.quantity,
      category: category ?? this.category,
      dcAmt: dcAmt ?? this.dcAmt,
      totAmt: totAmt ?? this.totAmt,
      taxblAmt: taxblAmt ?? this.taxblAmt,
      taxAmt: taxAmt ?? this.taxAmt,
      purchaseId: purchaseId ?? this.purchaseId,
      ttCatCd: ttCatCd ?? this.ttCatCd,
      propertyTyCd: propertyTyCd ?? this.propertyTyCd,
      roomTypeCd: roomTypeCd ?? this.roomTypeCd,
      isFuelManaged: isFuelManaged ?? this.isFuelManaged,
      avgCost: avgCost ?? this.avgCost,
      avgCostSource: avgCostSource ?? this.avgCostSource,
      lastAvgCostReceiptRef:
          lastAvgCostReceiptRef ?? this.lastAvgCostReceiptRef,
      rrp: rrp ?? this.rrp,
      rrpEffectiveDt: rrpEffectiveDt ?? this.rrpEffectiveDt,
    );
  }

  static Variant copyFromTransactionItem(TransactionItem item) {
    return Variant(
      id: item.variantId!,
      name: item.name,
      color: item.color,
      stock: item.stock,
      qty: item.qty.toDouble(),
      sku: item.sku,
      productId: item.productId,
      unit: item.unit,
      productName: item.productName,
      categoryId: item.categoryId,
      categoryName: item.categoryName,
      branchId: "",
      taxName: item.taxName,
      taxPercentage: item.taxPercentage,
      itemSeq: item.itemSeq,
      isrccCd: item.isrccCd,
      isrccNm: item.isrccNm,
      isrcRt: item.isrcRt,
      isrcAmt: item.isrcAmt,
      taxTyCd: item.taxTyCd,
      bcd: item.bcd,
      itemClsCd: item.itemClsCd,
      itemTyCd: item.itemTyCd,
      itemStdNm: item.itemStdNm,
      orgnNatCd: item.orgnNatCd,
      pkg: item.pkg,
      itemCd: item.itemCd,
      pkgUnitCd: item.pkgUnitCd,
      qtyUnitCd: item.qtyUnitCd,
      itemNm: item.itemNm,
      prc: item.prc.toDouble(),
      splyAmt: item.splyAmt?.toDouble(),
      tin: item.tin,
      bhfId: item.bhfId,
      dftPrc: item.dftPrc?.toDouble(),
      addInfo: item.addInfo,
      imageUrl: null,
      isrcAplcbYn: item.isrcAplcbYn,
      useYn: item.useYn,
      regrId: item.regrId,
      regrNm: item.regrNm,
      modrId: item.modrId,
      modrNm: item.modrNm,
      lastTouched: item.lastTouched,
      supplyPrice: item.supplyPrice?.toDouble(),
      retailPrice: item.retailPrice?.toDouble(),
      spplrItemClsCd: item.spplrItemClsCd,
      spplrItemCd: item.spplrItemCd,
      spplrItemNm: item.spplrItemNm,
      ebmSynced: item.ebmSynced,
      dcRt: item.dcRt?.toDouble(),
      totWt: item.totWt,
      netWt: item.netWt,
      spplrNm: item.spplrNm,
      agntNm: item.agntNm,
      invcFcurAmt: item.invcFcurAmt,
      invcFcurCd: item.invcFcurCd,
      invcFcurExcrt: item.invcFcurExcrt?.toDouble(),
      exptNatCd: item.exptNatCd,
      dclNo: item.dclNo,
      taskCd: item.taskCd,
      dclDe: item.dclDe,
      hsCd: item.hsCd,
      imptItemSttsCd: item.imptItemSttsCd,
      totAmt: item.totAmt?.toDouble(),
      taxblAmt: item.taxblAmt?.toDouble(),
      taxAmt: item.taxAmt?.toDouble(),
      dcAmt: item.dcAmt?.toDouble(),
    );
  }
}
