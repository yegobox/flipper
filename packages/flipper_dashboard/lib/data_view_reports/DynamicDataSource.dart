import 'package:flipper_dashboard/cashbook_form_rules.dart'
    show cashbookCategoryName;
import 'package:flipper_dashboard/export/utils/plu_detailed_report_row.dart';
import 'package:flipper_dashboard/popup_modal.dart';
import 'package:flipper_dashboard/Refund.dart';
import 'package:flipper_dashboard/services/transaction_receipt_actions_service.dart';
import 'package:flipper_models/helpers/transaction_report_payment_totals.dart';
import 'package:flipper_dashboard/transaction_report_cashier_profile.dart';
import 'package:flipper_dashboard/transaction_report_cashier_utils.dart';
import 'package:flipper_dashboard/transaction_report_mock_cashiers.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_datagrid/datagrid.dart';
import 'package:talker_flutter/talker_flutter.dart';

final talker = TalkerFlutter.init();

/// Shared so the grid's row actions reuse one receipt resolver.
final _receiptActions = TransactionReceiptActionsService();

/// Column count for transaction summary grid (non-PLU): receipt, cashier, customer, …, actions.
const int kTransactionSummaryColumnCount = 11;

String transactionReportReceiptLabel(ITransaction t) {
  final inv = t.invoiceNumber;
  final rec = t.receiptNumber;
  if (inv != null) return '#$inv';
  if (rec != null) return '#$rec';
  final id = t.id.toString();
  if (id.isEmpty) return '—';
  final short = id.length > 5 ? id.substring(0, 5) : id;
  return '#${short.toUpperCase()}';
}

/// Summary grid / export Customer column: stored name, else the phone captured on
/// the sale, else a dash so walk-in sales stay visually aligned with named ones.
String transactionReportCustomerLabel(ITransaction t) {
  final name = t.customerName?.trim();
  if (name != null && name.isNotEmpty) return name;
  // Fall back per field, not with `??`: an empty-string customerPhone is a
  // present value, so a single `??` would swallow the sale-time number.
  final phone = t.customerPhone?.trim();
  if (phone != null && phone.isNotEmpty) return phone;
  final salePhone = t.currentSaleCustomerPhoneNumber?.trim();
  if (salePhone != null && salePhone.isNotEmpty) return salePhone;
  return '—';
}

String _transactionReportStatusLabel(ITransaction tx) {
  final s = (tx.status ?? '').toLowerCase();
  final l10n = FlipperL10n.current;
  if (s == PARKED) return l10n.reportStatusParked;
  if (s == COMPLETE || s.contains('complete'))
    return l10n.reportStatusCompleted;
  if (s == 'partially_refunded') return l10n.refundStatusPartiallyRefunded;
  if (s == 'refunded') return l10n.refunded;
  if (s.contains('cancel')) return l10n.reportStatusCancelled;
  if (s == PENDING || s.contains('pending')) return l10n.reportStatusPending;
  return tx.status ?? '—';
}

/// Grid + export Type column: Cash In / Cash Out for cash book, followed by the
/// chosen category ("Cash Out · Rent"); else receipt code (NS, …).
String transactionReportGridTypeLabel(ITransaction t) {
  final rt = t.receiptType;
  if (rt != null &&
      (rt == TransactionType.cashIn || rt == TransactionType.cashOut)) {
    final category = cashbookCategoryName(t.transactionType);
    return category == null ? rt : '$rt · $category';
  }
  return rt ?? '-';
}

/// The Balance Due column of the grid and the summary export.
double reportBalanceDue(ITransaction tx) {
  // Copies, training, proforma, refunds, exchange returns and refunded sales
  // owe nothing. Their rows carry the model's default balance (the whole
  // subTotal, see ITransaction), not a debt.
  if (tx.isLoan != true &&
      !isOpenTicketForReportTotals(tx) &&
      (reportTotalsSign(tx) <= 0 || isRefundedSale(tx))) {
    return 0.0;
  }
  final rb = tx.remainingBalance;
  if (rb != null && rb > 0.01) return rb.toDouble();
  if (tx.isLoan == true) return (rb ?? 0.0).toDouble();
  return 0.0;
}

/// Display amount: expenses (cash out, etc.) show as negative in Transaction Reports.
double _signedReportMoney(double raw, ITransaction tx) {
  if (tx.isExpense == true) return -raw.abs();
  // Refund or item-exchange return: money that went back to the customer.
  if (isMoneyBackRow(tx)) return -raw.abs();
  return raw;
}

/// Row map for CSV/Excel summary export (keys match grid column names).
Map<String, Object?> transactionSummaryExportRow(
  ITransaction transaction,
  TransactionPaymentSums? sums, {
  Map<String, TransactionReportCashierProfile>? cashierDirectory,
}) {
  return {
    'Name': transactionReportReceiptLabel(transaction),
    'Cashier': transactionReportCashierDisplayLabel(
      transaction,
      directory: cashierDirectory,
    ),
    'Customer': transactionReportCustomerLabel(transaction),
    'Type': transactionReportGridTypeLabel(transaction),
    'Status': _transactionReportStatusLabel(transaction),
    'SaleTotal': _signedReportMoney(transaction.subTotal ?? 0.0, transaction),
    'ByHand': _signedReportMoney(
      transactionReportByHandForTotals(transaction, sums),
      transaction,
    ),
    'Credit': _signedReportMoney(
      transactionReportCreditForTotals(transaction, sums),
      transaction,
    ),
    'Tax': TransactionSummaryTax.taxColumn(transaction),
    'BalanceDue': reportBalanceDue(transaction),
    'Actions': '',
  };
}

/// Summarized report: Tax column matches stored totals or VAT-included extraction from [subTotal].
class TransactionSummaryTax {
  TransactionSummaryTax._();

  /// Negative for a refund or an item-exchange return (VAT handed back), as
  /// the sale total beside it is ([isMoneyBackRow]).
  static double taxColumn(ITransaction tx) {
    final tax = _unsignedTaxColumn(tx);
    return isMoneyBackRow(tx) ? -tax : tax;
  }

  static double _unsignedTaxColumn(ITransaction tx) {
    final stored = tx.taxAmount;
    if (stored != null && stored > 0) return stored.toDouble();
    if (tx.isExpense == true) return 0.0;
    final sub = tx.subTotal ?? 0.0;
    if (sub <= 0) return 0.0;
    if (!ProxyService.box.vatEnabled()) return 0.0;
    return double.parse((sub * 18 / 118).toStringAsFixed(2));
  }
}

abstract class DynamicDataSource<T> extends DataGridSource {
  List<T> data = [];
  bool showPluReport = false;
  List<DataGridRow> _dataGridRows = [];
  int _rowsPerPage = 10;

  /// When true, [data] is already one server page — skip local slicing in paging.
  bool serverSidePaging = false;

  /// Per-transaction payment breakdown for summary reports (optional).
  Map<String, TransactionPaymentSums>? paymentSumsByTransactionId;

  /// Supabase-backed staff directory for cashier column labels / avatars.
  Map<String, TransactionReportCashierProfile>? cashierDirectory;

  DynamicDataSource(
    List<T> initialData,
    int rowsPerPage, {
    this.showPluReport = false,
    this.paymentSumsByTransactionId,
    this.cashierDirectory,
    this.serverSidePaging = false,
  }) {
    data = initialData;
    _rowsPerPage = rowsPerPage;
    _dataGridRows = buildPaginatedDataGridRows();
    talker.info(
      'DynamicDataSource: Constructor - initialData.length: ${initialData.length}, _rowsPerPage: $_rowsPerPage, _dataGridRows.length: ${_dataGridRows.length}',
    );
  }

  void updateData(List<T> newData) {
    data = newData;
    _dataGridRows = buildPaginatedDataGridRows();
    talker.info(
      'DynamicDataSource: updateData - newData.length: ${newData.length}, _dataGridRows.length: ${_dataGridRows.length}',
    );
    notifyListeners();
  }

  void updateDataSource(
    List<T> newData,
    bool newShowPluReport, {
    Map<String, TransactionPaymentSums>? newPaymentSumsByTransactionId,
    Map<String, TransactionReportCashierProfile>? newCashierDirectory,
  }) {
    data = newData;
    showPluReport = newShowPluReport;
    if (newPaymentSumsByTransactionId != null) {
      paymentSumsByTransactionId = newPaymentSumsByTransactionId;
    }
    if (newCashierDirectory != null) {
      cashierDirectory = newCashierDirectory;
    }
    _dataGridRows = buildPaginatedDataGridRows();
    talker.info(
      'DynamicDataSource: updateDataSource - newData.length: ${newData.length}, newShowPluReport: $newShowPluReport, _dataGridRows.length: ${_dataGridRows.length}',
    );
    notifyListeners();
  }

  /// Loads ALL rows into the grid (bypassing rowsPerPage) so that
  /// SfDataGrid.exportToExcelWorkbook() can export every row, not just the current page.
  void loadAllRowsForExport() {
    _dataGridRows = data.map((item) {
      if (item is TransactionItem && showPluReport) {
        return _buildTransactionItemRow(item);
      } else if (item is ITransaction && !showPluReport) {
        return _buildITransactionRow(item);
      } else if (item is Variant) {
        return _buildStockRow(item);
      } else {
        final int numberOfColumns = showPluReport
            ? 10
            : kTransactionSummaryColumnCount;
        return DataGridRow(
          cells: List.generate(
            numberOfColumns,
            (index) => DataGridCell(columnName: 'empty', value: ''),
          ),
        );
      }
    }).toList();
    talker.info(
      'DynamicDataSource: loadAllRowsForExport - total rows: ${_dataGridRows.length}',
    );
    notifyListeners();
  }

  /// Restores paginated rows after export is done.
  void restorePagedRowsAfterExport(int pageIndex) {
    if (serverSidePaging) {
      _dataGridRows = buildPaginatedDataGridRows();
      notifyListeners();
      return;
    }
    final startIndex = pageIndex * _rowsPerPage;
    final endIndex = (startIndex + _rowsPerPage > data.length)
        ? data.length
        : startIndex + _rowsPerPage;
    if (startIndex < data.length) {
      _dataGridRows = data.getRange(startIndex, endIndex).map((item) {
        if (item is TransactionItem && showPluReport) {
          return _buildTransactionItemRow(item);
        } else if (item is ITransaction && !showPluReport) {
          return _buildITransactionRow(item);
        } else if (item is Variant) {
          return _buildStockRow(item);
        } else {
          final int numberOfColumns = showPluReport
              ? 10
              : kTransactionSummaryColumnCount;
          return DataGridRow(
            cells: List.generate(
              numberOfColumns,
              (index) => DataGridCell(columnName: 'empty', value: ''),
            ),
          );
        }
      }).toList();
    } else {
      _dataGridRows = buildPaginatedDataGridRows();
    }
    notifyListeners();
  }

  @override
  Future<bool> handlePageChange(int oldPageIndex, int newPageIndex) async {
    if (serverSidePaging) {
      talker.info(
        'DynamicDataSource: serverSidePaging handlePageChange — parent owns data slice',
      );
      return true;
    }
    talker.info(
      'DynamicDataSource: handlePageChange - oldPageIndex: $oldPageIndex, newPageIndex: $newPageIndex',
    );
    int startIndex = newPageIndex * _rowsPerPage;
    int endIndex = startIndex + _rowsPerPage;
    if (endIndex > data.length) {
      endIndex = data.length;
    }
    _dataGridRows = data.getRange(startIndex, endIndex).map((item) {
      if (item is TransactionItem && showPluReport) {
        return _buildTransactionItemRow(item);
      } else if (item is ITransaction && !showPluReport) {
        return _buildITransactionRow(item);
      } else if (item is Variant) {
        return _buildStockRow(item);
      } else {
        final int numberOfColumns = showPluReport
            ? 10
            : kTransactionSummaryColumnCount;
        return DataGridRow(
          cells: List.generate(
            numberOfColumns,
            (index) => DataGridCell(columnName: 'empty', value: ''),
          ),
        );
      }
    }).toList();
    talker.info(
      'DynamicDataSource: handlePageChange - _dataGridRows.length: ${_dataGridRows.length}',
    );
    notifyListeners();
    return true;
  }

  @override
  List<DataGridRow> get rows => _dataGridRows;

  List<DataGridRow> buildPaginatedDataGridRows() {
    return data.take(_rowsPerPage).map((item) {
      DataGridRow row;
      if (item is TransactionItem && showPluReport) {
        row = _buildTransactionItemRow(item);
      } else if (item is ITransaction && !showPluReport) {
        row = _buildITransactionRow(item);
      } else if (item is Variant) {
        row = _buildStockRow(item);
      } else {
        final int numberOfColumns = showPluReport
            ? 10
            : kTransactionSummaryColumnCount;
        row = DataGridRow(
          cells: List.generate(
            numberOfColumns,
            (index) => DataGridCell(columnName: 'empty', value: ''),
          ),
        );
      }
      debugPrint(
        '[DynamicDataSource] buildPaginatedDataGridRows: mode=${showPluReport ? 'detailed' : 'summary'}, cells=${row.getCells().length}',
      );
      return row;
    }).toList();
  }

  DataGridRow _buildStockRow(Variant variant) {
    return DataGridRow(
      cells: [
        DataGridCell<String>(
          columnName: 'Name',
          value: variant.productName ?? '',
        ),
        DataGridCell<double>(
          columnName: 'CurrentStock',
          value: variant.stock?.currentStock ?? 0.0,
        ),
        DataGridCell<double>(
          columnName: 'Price',
          value: variant.retailPrice ?? 0.0,
        ),
      ],
    );
  }

  DataGridRow _buildTransactionItemRow(TransactionItem transactionItem) {
    final taxRate = TransactionItemPluMetrics.taxRatePercent(transactionItem);
    final row = pluDetailedReportRow(transactionItem, taxRatePercent: taxRate);
    return DataGridRow(
      cells: [
        for (final name in kPluDetailedExportColumnNames)
          DataGridCell<dynamic>(columnName: name, value: row[name]),
      ],
    );
  }

  DataGridRow _buildITransactionRow(ITransaction trans) {
    final taxValue = TransactionSummaryTax.taxColumn(trans);
    final sums = paymentSumsByTransactionId?[trans.id.toString()];

    return DataGridRow(
      cells: [
        DataGridCell<String>(
          columnName: 'Name',
          value: transactionReportReceiptLabel(trans),
        ),
        DataGridCell<String>(
          columnName: 'Cashier',
          value: transactionReportCashierDisplayLabel(
            trans,
            directory: cashierDirectory,
          ),
        ),
        DataGridCell<String>(
          columnName: 'Customer',
          value: transactionReportCustomerLabel(trans),
        ),
        DataGridCell<String>(
          columnName: 'Type',
          value: transactionReportGridTypeLabel(trans),
        ),
        DataGridCell<String>(
          columnName: 'Status',
          value: _transactionReportStatusLabel(trans),
        ),
        DataGridCell<double>(
          columnName: 'SaleTotal',
          value: _signedReportMoney(trans.subTotal ?? 0.0, trans),
        ),
        DataGridCell<double>(
          columnName: 'ByHand',
          value: _signedReportMoney(
            transactionReportByHandForTotals(trans, sums),
            trans,
          ),
        ),
        DataGridCell<double>(
          columnName: 'Credit',
          value: _signedReportMoney(
            transactionReportCreditForTotals(trans, sums),
            trans,
          ),
        ),
        DataGridCell<double>(columnName: 'Tax', value: taxValue),
        DataGridCell<double>(
          columnName: 'BalanceDue',
          value: reportBalanceDue(trans),
        ),
        DataGridCell<String>(columnName: 'Actions', value: trans.id.toString()),
      ],
    );
  }

  T? getItemAt(int index) {
    if (index >= 0 && index < data.length) {
      return data[index];
    }
    return null;
  }

  /// Two decimal places for numeric cells (currency / PLU metrics); ints unchanged.
  static String _displayCellValue(dynamic value) {
    if (value == null) return '';
    if (value is int) return value.toString();
    if (value is double) return value.toStringAsFixed(2);
    if (value is num) return value.toDouble().toStringAsFixed(2);
    return value.toString();
  }

  ITransaction? _transactionForZReportRow(DataGridRow row) {
    for (final c in row.getCells()) {
      if (c.columnName == 'Actions') {
        final id = c.value?.toString();
        if (id == null || id.isEmpty) return null;
        for (final item in data) {
          if (item is ITransaction && item.id.toString() == id) {
            return item;
          }
        }
        return null;
      }
    }
    return null;
  }

  (Color bg, Color fg) _statusBadgeColors(String label) {
    final l = label.toLowerCase();
    if (l.contains('completed')) {
      return (const Color(0xFFDCFCE7), const Color(0xFF15803D));
    }
    if (l.contains('cancel')) {
      return (const Color(0xFFFEE2E2), const Color(0xFFB91C1C));
    }
    if (l.contains('pending') || l.contains('parked')) {
      return (const Color(0xFFFEF3C7), const Color(0xFFB45309));
    }
    return (Colors.grey.shade100, Colors.grey.shade800);
  }

  @override
  DataGridRowAdapter buildRow(DataGridRow row) {
    if (data.isEmpty) {
      return DataGridRowAdapter(
        cells: row.getCells().map<Widget>((_) {
          return Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.all(8.0),
            child: const SizedBox.shrink(),
          );
        }).toList(),
      );
    }

    if (!showPluReport && data.isNotEmpty && data.first is ITransaction) {
      return _buildZReportStyledRow(row);
    }

    final ix = _dataGridRows.indexOf(row);
    final isParked =
        ix >= 0 &&
        ix < data.length &&
        data[ix] is ITransaction &&
        ((data[ix] as ITransaction).status ?? '').toLowerCase() == PARKED;
    final bg = isParked ? Colors.amber.withValues(alpha: 0.08) : null;

    return DataGridRowAdapter(
      cells: row.getCells().map<Widget>((e) {
        return Container(
          alignment: Alignment.center,
          color: bg,
          padding: const EdgeInsets.all(8.0),
          child: Text(_displayCellValue(e.value)),
        );
      }).toList(),
    );
  }

  DataGridRowAdapter _buildZReportStyledRow(DataGridRow row) {
    final tx = _transactionForZReportRow(row);
    final isParked = tx != null && (tx.status ?? '').toLowerCase() == PARKED;
    final rowBg = isParked ? Colors.amber.withValues(alpha: 0.06) : null;
    final sym = ProxyService.box.defaultCurrency();

    Widget actionPillButton({
      required IconData icon,
      required VoidCallback onTap,
      required String tooltip,
    }) {
      const radius = BorderRadius.all(Radius.circular(8));
      return Tooltip(
        message: tooltip,
        child: Material(
          color: const Color(0xFFF3F4F6),
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: const Color(0xFFE5E7EB)),
              ),
              child: Icon(icon, size: 16, color: const Color(0xFF6B7280)),
            ),
          ),
        ),
      );
    }

    Widget cellFor(DataGridCell e) {
      final name = e.columnName;
      if (name == 'Name') {
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Text(
            e.value?.toString() ?? '',
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: Color(0xFF111827),
            ),
          ),
        );
      }
      if (name == 'Cashier') {
        final label = tx != null
            ? transactionReportCashierDisplayLabel(
                tx,
                directory: cashierDirectory,
              )
            : (e.value?.toString() ?? '');
        final tint = tx != null
            ? transactionReportCashierAvatarColor(
                tx,
                directory: cashierDirectory,
              )
            : const Color(0xFF2563EB);
        final initials = tx != null
            ? transactionReportCashierInitials(tx, directory: cashierDirectory)
            : initialsFromLabel(label);
        return Container(
          color: rowBg,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: tint,
                child: Text(
                  initials,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: Color(0xFF111827),
                  ),
                ),
              ),
            ],
          ),
        );
      }
      if (name == 'Customer') {
        final label = tx != null
            ? transactionReportCustomerLabel(tx)
            : (e.value?.toString() ?? '');
        final unnamed = label == '—' || label.isEmpty;
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            unnamed ? '—' : label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: unnamed ? FontWeight.w500 : FontWeight.w600,
              color: unnamed
                  ? const Color(0xFF9CA3AF)
                  : const Color(0xFF111827),
            ),
          ),
        );
      }
      if (name == 'Type') {
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            e.value?.toString() ?? '',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
        );
      }
      if (name == 'Status') {
        final label = e.value?.toString() ?? '';
        // Colour from the raw status: the label is localized.
        final (badgeBg, badgeFg) = _statusBadgeColors(tx?.status ?? label);
        return Container(
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 11,
                color: badgeFg,
              ),
            ),
          ),
        );
      }
      if (name == 'SaleTotal') {
        final v = (e.value is num) ? (e.value as num).toDouble() : 0.0;
        final red = v < -0.0001;
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            '$sym ${v.toStringAsFixed(2)}',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: red ? const Color(0xFFDC2626) : const Color(0xFF111827),
            ),
          ),
        );
      }
      if (name == 'ByHand' || name == 'Tax') {
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            _displayCellValue(e.value),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
        );
      }
      if (name == 'Credit') {
        final v = (e.value is num) ? (e.value as num).toDouble() : 0.0;
        final tint = v > 0.0001
            ? const Color(0xFFD97706)
            : const Color(0xFF374151);
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            _displayCellValue(e.value),
            style: TextStyle(
              fontSize: 13,
              fontWeight: v > 0.0001 ? FontWeight.w700 : FontWeight.w600,
              color: tint,
            ),
          ),
        );
      }
      if (name == 'BalanceDue') {
        final v = (e.value is num) ? (e.value as num).toDouble() : 0.0;
        final due = v > 0.01;
        return Container(
          alignment: Alignment.centerLeft,
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            _displayCellValue(e.value),
            style: TextStyle(
              fontWeight: due ? FontWeight.w700 : FontWeight.w600,
              fontSize: 13,
              color: due ? const Color(0xFFDC2626) : const Color(0xFF374151),
            ),
          ),
        );
      }
      if (name == 'Actions' && tx != null) {
        return Container(
          color: rowBg,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          alignment: Alignment.center,
          child: Builder(
            builder: (ctx) {
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  actionPillButton(
                    icon: Icons.visibility_outlined,
                    tooltip: ctx.flipperL10n.reportView,
                    onTap: () {
                      showDialog<void>(
                        barrierDismissible: true,
                        context: ctx,
                        builder: (context) => OptionModal(
                          child: Refund(
                            refundAmount: tx.subTotal ?? 0,
                            transactionId: tx.id.toString(),
                            currency: sym,
                            transaction: tx,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 6),
                  actionPillButton(
                    icon: Icons.print_outlined,
                    tooltip: ctx.flipperL10n.reportPrint,
                    onTap: () => _receiptActions.printReceipt(ctx, tx),
                  ),
                ],
              );
            },
          ),
        );
      }
      return Container(
        alignment: Alignment.centerLeft,
        color: rowBg,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(
          _displayCellValue(e.value),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      );
    }

    return DataGridRowAdapter(
      cells: row.getCells().map<Widget>((e) => cellFor(e)).toList(),
    );
  }
}
