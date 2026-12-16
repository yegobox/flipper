import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

/// Colors of the Transaction dialog (`Refund.dart`) this section sits in.
abstract final class _Colors {
  static const surface2 = Color(0xFFF8F9FC);
  static const line = Color(0xFFE8ECF4);
  static const ink1 = Color(0xFF111827);
  static const ink3 = Color(0xFF6B7280);
  static const blue = Color(0xFF2563EB);
}

/// Amounts in the app font with even-width digits, as the dialog does.
TextStyle _figures({double? fontSize, FontWeight? fontWeight, Color? color}) =>
    TextStyle(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

/// Reads one transaction's lines.
typedef SaleLinesFetch = Future<List<TransactionItem>> Function(String id);

/// The sale whose lines [tx] shows when it has none of its own: the original
/// of a copy or refund saved before its lines were copied onto it. Null for an
/// exchange return, which holds only the returned lines, and for a row that is
/// its own original.
String? saleLinesFallbackId(ITransaction? tx) {
  if (tx == null || tx.exchangeId != null) return null;
  final original = tx.originalTransactionId?.trim() ?? '';
  if (original.isEmpty || original == tx.id) return null;
  return original;
}

/// Reads the lines of [transactionId] with [fetch], then those of
/// [fallbackTransactionId] when it has none. Each read gives up after
/// [readTimeout]. Lines come back oldest first (no date sorts first); a failed
/// or stalled read gives none.
Future<List<TransactionItem>> loadSaleLines({
  required String transactionId,
  String? fallbackTransactionId,
  required SaleLinesFetch fetch,
  Duration readTimeout = const Duration(seconds: 5),
}) async {
  try {
    var lines = await fetch(transactionId).timeout(readTimeout);
    final fallback = fallbackTransactionId?.trim() ?? '';
    if (lines.isEmpty && fallback.isNotEmpty && fallback != transactionId) {
      lines = await fetch(fallback).timeout(readTimeout);
    }
    final sorted = List<TransactionItem>.of(lines);
    final never = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    sorted.sort(
      (a, b) => (a.createdAt ?? never).compareTo(b.createdAt ?? never),
    );
    return sorted;
  } catch (_) {
    return const <TransactionItem>[];
  }
}

/// What the customer paid for [item]: its stored total after discount, else
/// `qty x price` less the discount. A zero total is not trusted: copy rows
/// store 0 when the sale line had none.
num saleLineTotal(TransactionItem item) {
  final stored = item.totAmt;
  if (stored != null && stored > 0) return stored;
  return item.qty * item.price - (item.dcAmt ?? 0);
}

/// `2` for whole quantities, `1.50` otherwise.
String saleLineQtyLabel(num qty) =>
    qty % 1 == 0 ? qty.toStringAsFixed(0) : qty.toStringAsFixed(2);

/// Avatar initials: first letters of the first two words, else the first two
/// letters, else `??`.
String saleLineInitials(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '??';
  final parts = trimmed.split(RegExp(r'\s+'));
  if (parts.length >= 2) {
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }
  if (trimmed.length >= 2) return trimmed.substring(0, 2).toUpperCase();
  return trimmed.toUpperCase();
}

/// What was sold on a transaction, laid out like the parked-ticket review
/// panel's items card: initials, name, `qty x price` and the line total.
///
/// Reads the lines once through [transactionItemsProvider] (no live query), so
/// opening the dialog adds no Ditto observer. Long sales show [collapsedCount]
/// lines and a toggle for the rest.
class SaleLineItems extends ConsumerStatefulWidget {
  const SaleLineItems({
    super.key,
    required this.transactionId,
    required this.currency,
    this.branchId,
    this.fallbackTransactionId,
    this.fetchLines,
  });

  final String transactionId;
  final String currency;

  /// Branch the lines were written under; null reads the session branch.
  final String? branchId;

  /// See [saleLinesFallbackId].
  final String? fallbackTransactionId;

  /// Tests pass a fake; the app reads [transactionItemsProvider].
  final SaleLinesFetch? fetchLines;

  static const collapsedCount = 4;

  @override
  ConsumerState<SaleLineItems> createState() => _SaleLineItemsState();
}

class _SaleLineItemsState extends ConsumerState<SaleLineItems> {
  late Future<List<TransactionItem>> _future;
  final _openReads = <ProviderSubscription<Object?>>{};
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant SaleLineItems oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transactionId != widget.transactionId ||
        oldWidget.fallbackTransactionId != widget.fallbackTransactionId ||
        oldWidget.branchId != widget.branchId) {
      _closeReads();
      _expanded = false;
      _future = _load();
    }
  }

  @override
  void dispose() {
    _closeReads();
    super.dispose();
  }

  void _closeReads() {
    for (final sub in _openReads) {
      sub.close();
    }
    _openReads.clear();
  }

  Future<List<TransactionItem>> _load() => loadSaleLines(
    transactionId: widget.transactionId,
    fallbackTransactionId: widget.fallbackTransactionId,
    fetch: widget.fetchLines ?? _readProvider,
  );

  /// First value of the (auto-disposing) items provider, held by a listener
  /// until it lands so the provider is not disposed mid-read.
  Future<List<TransactionItem>> _readProvider(String id) {
    final done = Completer<List<TransactionItem>>();
    late final ProviderSubscription<AsyncValue<List<TransactionItem>>> sub;
    sub = ref.listenManual(
      transactionItemsProvider(transactionId: id, branchId: widget.branchId),
      (_, next) {
        if (done.isCompleted) return;
        switch (next) {
          case AsyncData(:final value):
            done.complete(value);
          case AsyncError(:final error, :final stackTrace):
            done.completeError(error, stackTrace);
          default:
        }
      },
      fireImmediately: true,
    );
    _openReads.add(sub);
    return done.future.whenComplete(() {
      if (_openReads.remove(sub)) sub.close();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return FutureBuilder<List<TransactionItem>>(
      future: _future,
      builder: (context, snap) {
        final loading = snap.connectionState != ConnectionState.done;
        final lines = snap.data ?? const <TransactionItem>[];
        final collapsible = lines.length > SaleLineItems.collapsedCount;
        final shown = collapsible && !_expanded
            ? lines.take(SaleLineItems.collapsedCount).toList()
            : lines;

        final Widget body;
        if (loading) {
          body = const Padding(
            padding: EdgeInsets.all(16),
            child: Text('…', style: TextStyle(color: _Colors.ink3)),
          );
        } else if (lines.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              l10n.saleNoLineItems,
              style: const TextStyle(fontSize: 13.5, color: _Colors.ink3),
            ),
          );
        } else {
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < shown.length; i++) ...[
                if (i > 0) Container(height: 1, color: _Colors.line),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: _SaleLineRow(
                    item: shown[i],
                    swatchColor:
                        _SaleLineRow.swatches[i % _SaleLineRow.swatches.length],
                    currency: widget.currency,
                  ),
                ),
              ],
              if (collapsible) ...[
                Container(height: 1, color: _Colors.line),
                TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  style: TextButton.styleFrom(
                    foregroundColor: _Colors.blue,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.vertical(
                        bottom: Radius.circular(14),
                      ),
                    ),
                  ),
                  child: Text(
                    _expanded
                        ? l10n.saleItemsShowLess
                        : l10n.saleItemsShowAll('${lines.length}'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n
                  .ticketItemsSectionCount(loading ? '…' : '${lines.length}')
                  .toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: _Colors.ink3,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: _Colors.surface2,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _Colors.line),
              ),
              child: body,
            ),
          ],
        );
      },
    );
  }
}

/// One sold line: the parked-ticket review row in the dialog's fonts.
class _SaleLineRow extends StatelessWidget {
  const _SaleLineRow({
    required this.item,
    required this.swatchColor,
    required this.currency,
  });

  final TransactionItem item;
  final Color swatchColor;
  final String currency;

  /// Same avatar colors as the parked-ticket review panel.
  static const swatches = [
    Color(0xFF7C3AED),
    Color(0xFF3B82F6),
    Color(0xFF2563EB),
    Color(0xFF6B4EA2),
  ];

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,##0.00');
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: swatchColor, shape: BoxShape.circle),
          child: Text(
            saleLineInitials(item.name),
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 11,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                  color: _Colors.ink1,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${saleLineQtyLabel(item.qty)} x '
                '$currency ${money.format(item.price)}',
                style: _figures(fontSize: 12, color: _Colors.ink3),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '$currency ${money.format(saleLineTotal(item))}',
          style: _figures(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: _Colors.ink1,
          ),
        ),
      ],
    );
  }
}
