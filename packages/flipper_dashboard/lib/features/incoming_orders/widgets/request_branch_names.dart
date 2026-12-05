import 'package:flipper_models/db_model_export.dart';

String? _nonEmpty(String? s) => s == null || s.trim().isEmpty ? null : s;

/// The requester's branch name: the name it stored on the request, then the
/// branch document if this device has it, then a live lookup ([lookedUp]).
///
/// The stored name comes first because the other business's branches are
/// never synced to this device, so a lookup alone shows "Unknown".
String? requesterBranchName(InventoryRequest request, {String? lookedUp}) =>
    _nonEmpty(request.subBranchName) ??
    _nonEmpty(request.branch?.name) ??
    _nonEmpty(lookedUp);

/// The branch asked to fulfil the request: the name stored on it, then a
/// live lookup ([lookedUp]).
String? supplierBranchName(InventoryRequest request, {String? lookedUp}) =>
    _nonEmpty(request.mainBranchName) ?? _nonEmpty(lookedUp);
