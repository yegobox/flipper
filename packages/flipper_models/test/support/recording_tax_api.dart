import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:mocktail/mocktail.dart';

RwApiResponse ok() => RwApiResponse(resultCd: '000', resultMsg: 'ok');

/// A reply with no resultCd: what a silent VSDC or gateway gives (999).
RwApiResponse noReply() => RwApiResponse.fromJson(<String, dynamic>{});

/// [TaxApi] fake that records the order and arguments of the RRA item
/// registration calls (saveItems, saveStockItems, saveStockMaster). Each
/// call answers with the next queued reply, or the last one once the queue
/// is down to one. A queued `Future<RwApiResponse>` is the answer when it
/// completes; any other queued [Object] that is not a reply is thrown.
/// Everything else falls through to [Mock.noSuchMethod].
class RecordingTaxApi extends Mock implements TaxApi {
  RecordingTaxApi([List<String>? order]) : order = order ?? [];

  /// Calls in order: `item:<id>`, `io:<sarTyCd>:<sarNo>`, `master:<id>`.
  final List<String> order;
  final List<Variant> savedItems = [];
  final List<Map<String, dynamic>> ioCalls = [];
  final List<Map<String, dynamic>> masterCalls = [];

  final List<Object> itemReplies = [ok()];
  final List<Object> ioReplies = [ok()];
  final List<Object> masterReplies = [ok()];

  int get itemCount => savedItems.length;
  int get ioCount => ioCalls.length;
  int get masterCount => masterCalls.length;

  Future<RwApiResponse> _answer(List<Object> replies) async {
    final next = replies.length > 1 ? replies.removeAt(0) : replies.first;
    if (next is RwApiResponse) return next;
    if (next is Future<RwApiResponse>) return next;
    throw next;
  }

  @override
  Future<RwApiResponse> saveItem({
    required Variant variation,
    required String URI,
  }) {
    order.add('item:${variation.id}');
    savedItems.add(variation);
    return _answer(itemReplies);
  }

  @override
  Future<RwApiResponse> saveStockItems({
    required List<TransactionItem> items,
    bool updateMaster = true,
    required String tinNumber,
    required String bhFId,
    String? customerName,
    String? custTin,
    String? regTyCd = "A",
    required String sarTyCd,
    bool isStockIn = false,
    String? custBhfId,
    required double totalSupplyPrice,
    required double totalvat,
    required double totalAmount,
    required String remark,
    required DateTime ocrnDt,
    String? sarNo,
    required String URI,
    num? invoiceNumber,
    num? approvedQty,
    bool includeCustomerFields = false,
  }) {
    order.add('io:$sarTyCd:$sarNo');
    ioCalls.add({
      'sarTyCd': sarTyCd,
      'sarNo': sarNo,
      'invoiceNumber': invoiceNumber,
      'qty': items.single.qty,
      'variantId': items.single.variantId,
      'totalSupplyPrice': totalSupplyPrice,
      'totalAmount': totalAmount,
      'tinNumber': tinNumber,
      'bhFId': bhFId,
      'updateMaster': updateMaster,
      'URI': URI,
    });
    return _answer(ioReplies);
  }

  @override
  Future<RwApiResponse> saveStockMaster({
    required Variant variant,
    required String URI,
    num? approvedQty,
    double? stockMasterQty,
  }) {
    order.add('master:${variant.id}');
    masterCalls.add({
      'variantId': variant.id,
      'approvedQty': approvedQty,
      'stockMasterQty': stockMasterQty,
      'URI': URI,
    });
    return _answer(masterReplies);
  }
}
