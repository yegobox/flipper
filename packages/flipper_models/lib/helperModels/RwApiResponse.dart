import 'package:json_annotation/json_annotation.dart';
import 'package:supabase_models/brick/models/all_models.dart' as models;
import 'package:supabase_models/brick/models/purchase.model.dart';
import 'variant_converter.dart';
import 'purchase_converter.dart';

// Import the generated file for JSON serialization

part 'RwApiResponse.g.dart';

@JsonSerializable()
class RwApiResponse {
  final String resultCd;
  final String resultMsg;
  final String? resultDt;
  final Data? data;

  /// Local-only: [invcNo] sent to RRA in saveSales (may differ after 924 retries).
  @JsonKey(includeFromJson: false, includeToJson: false)
  int? usedInvcNo;

  /// Local-only: another computer signs and prints this receipt, so there is
  /// nothing here to print. RRA has not answered yet.
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool delegated;

  RwApiResponse({
    required this.resultCd,
    required this.resultMsg,
    this.resultDt,
    this.data,
    this.usedInvcNo,
    this.delegated = false,
  });

  /// Code given to a reply that carries none (see [fromJson]).
  static const noReplyCode = '999';

  /// True for a reply that had no `resultCd`: RRA never answered, so callers
  /// that ignore the result must still treat it as a failure.
  bool get isNoReply => resultCd == noReplyCode;

  /// Throws unless RRA accepted [step] (`resultCd` 000), for callers that would
  /// otherwise carry on as if it had.
  void throwIfNotOk(String step) {
    if (resultCd == '000') return;
    throw Exception(
      'RRA $step failed: ${resultMsg.isEmpty ? 'no message' : resultMsg} ($resultCd)',
    );
  }

  /// Tolerant of a reply with no `resultCd` / `resultMsg`: a gateway error, a
  /// proxy timeout or an RRA fault can send `{}` or `{"message": ...}`, and the
  /// generated cast then threw `type 'Null' is not a subtype of type 'String'
  /// in type cast`, which a shop saw as "Could not save product" with no hint
  /// of the cause. A missing code is a failure ([noReplyCode]), never a success.
  factory RwApiResponse.fromJson(Map<String, dynamic> json) {
    String clean(Object? v) => v?.toString().trim() ?? '';
    final code = clean(json['resultCd']);
    // First non-empty candidate after trimming, so a blank `message` does not
    // hide a real `error`.
    final msg = [
      json['resultMsg'],
      json['message'],
      json['error'],
      json['detail'],
    ].map(clean).firstWhere((m) => m.isNotEmpty, orElse: () => '');
    return _$RwApiResponseFromJson({
      ...json,
      'resultCd': code.isEmpty ? noReplyCode : code,
      'resultMsg': msg.isEmpty
          ? 'No answer from the tax server (empty reply)'
          : msg,
    });
  }

  Map<String, dynamic> toJson() => _$RwApiResponseToJson(this);
}

@JsonSerializable()
class Data {
  final int? rcptNo;
  final String? intrlData;
  final String? rcptSign;
  final int? totRcptNo;
  final String? vsdcRcptPbctDate;
  final String? sdcId;
  final String? mrcNo;
  @VariantConverter()
  @JsonKey(name: 'itemList')
  List<models.Variant>? itemList;

  @PurchaseConverter()
  @JsonKey(name: 'saleList')
  List<models.Purchase>? saleList;

  Data({
    this.rcptNo,
    this.intrlData,
    this.rcptSign,
    this.totRcptNo,
    this.vsdcRcptPbctDate,
    this.sdcId,
    this.mrcNo,
    this.itemList,
    this.saleList,
  });

  factory Data.fromJson(Map<String, dynamic> json) => _$DataFromJson(json);

  Map<String, dynamic> toJson() => _$DataToJson(this);
}
