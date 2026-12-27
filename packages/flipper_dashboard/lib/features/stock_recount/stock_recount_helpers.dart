import 'dart:async';

import 'package:flipper_dashboard/transaction_report_cashier_utils.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_models/brick/models/stock_recount_item.model.dart';
import 'package:supabase_models/brick/models/variant.model.dart';

import 'stock_recount_tokens.dart';

final _qtyFormat = NumberFormat.decimalPattern('en_US');
final _dateFormat = DateFormat('MMM dd, yyyy');
final _timeFormat = DateFormat('HH:mm');

abstract final class StockRecountHelpers {
  static TextStyle text({
    double size = 14,
    FontWeight weight = FontWeight.w500,
    Color color = StockRecountTokens.ink1,
    bool tabular = false,
    double? letterSpacing,
  }) {
    // Platform / theme fonts only — no Google Fonts runtime fetch (see FlipperTheme).
    return TextStyle(
      fontSize: size,
      fontWeight: weight,
      color: color,
      letterSpacing: letterSpacing,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );
  }

  static String formatQty(num value) => _qtyFormat.format(value);

  /// What an item goes by on a recount: its SKU, else its item code or barcode.
  static String? skuOf(Variant variant) {
    for (final code in [variant.sku, variant.itemCd, variant.bcd]) {
      final shown = code?.trim() ?? '';
      if (shown.isNotEmpty) return shown;
    }
    return null;
  }

  static String formatSignedVariance(num value) {
    if (value == 0) return '0';
    final prefix = value > 0 ? '+' : '';
    return '$prefix${formatQty(value)}';
  }

  static String formatDateTime(DateTime dt) =>
      '${_dateFormat.format(dt.toLocal())} · ${_timeFormat.format(dt.toLocal())}';

  static String formatDate(DateTime dt) => _dateFormat.format(dt.toLocal());

  static String formatTime(DateTime dt) => _timeFormat.format(dt.toLocal());

  static String initials(String name) {
    final cleaned = name.replaceAll(RegExp(r'[^\w\s]'), ' ').trim();
    final parts = cleaned.split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    final list = parts.toList();
    if (list.isEmpty) return '?';
    if (list.length == 1) {
      return list.first
          .substring(0, list.first.length.clamp(0, 2))
          .toUpperCase();
    }
    return '${list[0][0]}${list[1][0]}'.toUpperCase();
  }

  static Color swatchColor(String name) {
    var hash = 0;
    for (final code in name.codeUnits) {
      hash = code + ((hash << 5) - hash);
    }
    final index = hash.abs() % StockRecountTokens.swatchPalette.length;
    return StockRecountTokens.swatchPalette[index];
  }

  static double horizontalPadding(double width) => width <= 560 ? 16 : 20;

  /// Display label for a recount status wire value (`draft`, `submitted`,
  /// `synced`, or the `all` filter). Unknown values are shown as-is.
  static String statusLabel(FlipperAppLocalizations l10n, String status) =>
      switch (status) {
        'all' => l10n.stockRecountStatusAll,
        'draft' => l10n.stockRecountStatusDraft,
        'submitted' => l10n.stockRecountStatusSubmitted,
        'synced' => l10n.stockRecountStatusSynced,
        _ => status,
      };
}

class RecountItemStats {
  const RecountItemStats({
    required this.count,
    required this.match,
    required this.over,
    required this.short,
    required this.net,
    required this.sysTot,
    required this.cntTot,
  });

  factory RecountItemStats.fromItems(List<StockRecountItem> items) {
    var match = 0;
    var over = 0;
    var short = 0;
    var net = 0.0;
    var sysTot = 0.0;
    var cntTot = 0.0;
    for (final item in items) {
      final diff = item.difference;
      if (diff == 0) {
        match++;
      } else if (diff > 0) {
        over++;
      } else {
        short++;
      }
      net += diff;
      sysTot += item.previousQuantity;
      cntTot += item.countedQuantity;
    }
    return RecountItemStats(
      count: items.length,
      match: match,
      over: over,
      short: short,
      net: net,
      sysTot: sysTot,
      cntTot: cntTot,
    );
  }

  final int count;
  final int match;
  final int over;
  final int short;
  final double net;
  final double sysTot;
  final double cntTot;
}

/// Resolves a human-readable counter name for PDF export (never raw UUID when avoidable).
abstract final class StockRecountExportContext {
  static Future<String> resolveCounterName({String? userId}) async {
    final currentId = ProxyService.box.getUserId()?.trim();
    final targetId = (userId ?? currentId)?.trim();

    final stored = ProxyService.box.getUserName()?.trim();
    if (stored != null &&
        stored.isNotEmpty &&
        !agentIdLooksLikeOpaqueTechnicalId(stored)) {
      if (targetId == null || targetId == currentId) return stored;
    }

    if (targetId != null &&
        targetId.isNotEmpty &&
        ProxyService.ditto.isReady()) {
      try {
        final access = await ProxyService.ditto
            .getUserAccess(targetId)
            .timeout(const Duration(seconds: 3));
        final name = access?['name']?.toString().trim();
        if (name != null && name.isNotEmpty) return name;
      } catch (_) {}
    }

    if (stored != null &&
        stored.isNotEmpty &&
        !agentIdLooksLikeOpaqueTechnicalId(stored)) {
      return stored;
    }

    final phone = ProxyService.box.getUserPhone()?.trim();
    if (phone != null && phone.isNotEmpty) return phone;

    if (targetId != null && !agentIdLooksLikeOpaqueTechnicalId(targetId)) {
      return cashierLabelFromAgentId(targetId);
    }

    return FlipperL10n.current.stockRecountFallbackAgent;
  }

  /// Branch display name for the PDF header — never the raw branch UUID.
  static Future<String> resolveBranchName(String branchId) async {
    try {
      final id = ProxyService.box.getBranchId() ?? branchId;
      final branch = await ProxyService.strategy
          .activeBranch(branchId: id)
          .timeout(const Duration(seconds: 5));
      final name = branch.name?.trim();
      if (name != null && name.isNotEmpty) return name;
    } catch (_) {}
    return FlipperL10n.current.stockRecountFallbackBranch;
  }

  /// [variantSkus] for the PDF, which waits for them: none when the lookup
  /// fails or takes too long.
  static Future<Map<String, String>> resolveVariantSkus(
    List<StockRecountItem> items,
  ) async {
    try {
      return await variantSkus(items).timeout(const Duration(seconds: 8));
    } catch (_) {
      return {};
    }
  }

  /// [StockRecountHelpers.skuOf] by variant id, without the items that have
  /// none. Throws when the lookup fails.
  static Future<Map<String, String>> variantSkus(
    List<StockRecountItem> items,
  ) async {
    final ids = items
        .map((i) => i.variantId)
        .where((id) => id.trim().isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return {};

    final variants = await ProxyService.strategy.batchGetVariantsByIds(ids);
    final skus = <String, String>{};
    for (final entry in variants.entries) {
      final sku = StockRecountHelpers.skuOf(entry.value);
      if (sku != null) skus[entry.key] = sku;
    }
    return skus;
  }
}
