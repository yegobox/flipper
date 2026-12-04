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

  RwApiResponse({
    required this.resultCd,
    required this.resultMsg,
    this.resultDt,
    this.data,
    this.usedInvcNo,
  });

  /// Tolerant of a reply with no `resultCd` / `resultMsg`: a gateway error, a
  /// proxy timeout or an RRA fault can send `{}` or `{"message": ...}`, and the
  /// generated cast then threw `type 'Null' is not a subtype of type 'String'
  /// in type cast`, which a shop saw as "Could not save product" with no hint
  /// of the cause. A missing code is a failure ('999'), never a success.
  factory RwApiResponse.fromJson(Map<String, dynamic> json) {
    final code = json['resultCd']?.toString().trim() ?? '';
    final msg = json['resultMsg']?.toString().trim() ?? '';
    final fallback = (json['message'] ?? json['error'] ?? json['detail'])
        ?.toString()
        .trim();
    return _$RwApiResponseFromJson({
      ...json,
      'resultCd': code.isEmpty ? '999' : code,
      'resultMsg': msg.isNotEmpty
          ? msg
          : (fallback != null && fallback.isNotEmpty
                ? fallback
                : 'No answer from the tax server (empty reply)'),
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
