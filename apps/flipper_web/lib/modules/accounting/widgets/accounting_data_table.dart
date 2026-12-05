import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_icon.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_show_more.dart';
import 'package:flutter/material.dart';

class AccountingTableColumn {
  const AccountingTableColumn({
    required this.label,
    this.align = TextAlign.left,
    this.width,
  });

  final String label;
  final TextAlign align;
  final double? width;
}

/// A Books table. It shows [pageSize] rows, then a "Show more" button that
/// adds another page, so a long list never lays out every row at once.
class AccountingDataTable extends StatefulWidget {
  const AccountingDataTable({
    super.key,
    required this.columns,
    required this.rows,
    this.mutedRow,
    this.onRowTap,
    this.rowTapExcludeTrailingColumns = 0,
    this.pageSize = kAccountingTablePageSize,
    this.highlightIndex,
    this.highlightKey,
  });

  final List<AccountingTableColumn> columns;
  final List<List<Widget>> rows;
  final bool Function(int index)? mutedRow;
  final void Function(int index)? onRowTap;

  /// Trailing columns (e.g. row menu) that should not trigger [onRowTap].
  final int rowTapExcludeTrailingColumns;

  /// Rows shown at first and added per "Show more" tap.
  final int pageSize;

  /// Row to tint (a search result pointing at it). The page widens to include
  /// it, and [highlightKey], when given, is attached to its first cell so the
  /// owner can scroll to it.
  final int? highlightIndex;
  final GlobalKey? highlightKey;

  @override
  State<AccountingDataTable> createState() => _AccountingDataTableState();
}

class _AccountingDataTableState extends State<AccountingDataTable> {
  late int _shown = widget.pageSize;

  @override
  Widget build(BuildContext context) {
    final columns = widget.columns;
    final allRows = widget.rows;
    final highlightIndex = widget.highlightIndex;
    if (highlightIndex != null && highlightIndex >= _shown) {
      _shown = (highlightIndex ~/ widget.pageSize + 1) * widget.pageSize;
    }
    final shown = allRows.length < _shown ? allRows.length : _shown;
    final rows = allRows.sublist(0, shown);
    final mutedRow = widget.mutedRow;
    final onRowTap = widget.onRowTap;
    final rowTapExcludeTrailingColumns = widget.rowTapExcludeTrailingColumns;
    final table = AccountingCard(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AccountingTokens.radiusLg),
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Table(
                  defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                  columnWidths: {
                    for (var i = 0; i < columns.length; i++)
                      if (columns[i].width != null)
                        i: FixedColumnWidth(columns[i].width!),
                  },
                  children: [
                    TableRow(
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AccountingTokens.line),
                        ),
                      ),
                      children: [
                        for (final col in columns)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
                            child: Align(
                              alignment: col.align == TextAlign.right
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: Text(
                                col.label.toUpperCase(),
                                style: AccountingTokens.tableHead,
                              ),
                            ),
                          ),
                      ],
                    ),
                    for (var ri = 0; ri < rows.length; ri++)
                      TableRow(
                        decoration: BoxDecoration(
                          color: ri == highlightIndex
                              ? AccountingTokens.accentTint
                              : Colors.transparent,
                          border: Border(
                            bottom: BorderSide(
                              color: ri == rows.length - 1
                                  ? Colors.transparent
                                  : AccountingTokens.line.withValues(
                                      alpha: 0.65,
                                    ),
                            ),
                          ),
                        ),
                        children: [
                          for (var ci = 0; ci < rows[ri].length; ci++)
                            _Cell(
                              muted: mutedRow?.call(ri) ?? false,
                              onTap:
                                  onRowTap == null ||
                                      ci >=
                                          columns.length -
                                              rowTapExcludeTrailingColumns
                                  ? null
                                  : () => onRowTap(ri),
                              align: columns[ci].align,
                              child: ri == highlightIndex && ci == 0
                                  ? KeyedSubtree(
                                      key: widget.highlightKey,
                                      child: rows[ri][ci],
                                    )
                                  : rows[ri][ci],
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    if (shown >= allRows.length) return table;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        table,
        AccountingShowMore(
          remaining: allRows.length - shown,
          pageSize: widget.pageSize,
          onPressed: () => setState(() => _shown += widget.pageSize),
        ),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    required this.child,
    required this.align,
    this.muted = false,
    this.onTap,
  });

  final Widget child;
  final TextAlign align;
  final bool muted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Opacity(
      opacity: muted ? 0.55 : 1,
      child: Align(
        alignment: align == TextAlign.right
            ? Alignment.centerRight
            : Alignment.centerLeft,
        child: child,
      ),
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: AccountingTokens.surface2,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: content,
        ),
      ),
    );
  }
}

/// Handoff `.rec-ic` — blue tinted icon box in recurring table rows.
class RecurringIconBox extends StatelessWidget {
  const RecurringIconBox({super.key, required this.icon});

  final AccIcon icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: AccountingTokens.accentTint,
        borderRadius: BorderRadius.circular(9),
      ),
      alignment: Alignment.center,
      child: AccountingIcon(
        icon: icon,
        size: 17,
        color: AccountingTokens.accent,
      ),
    );
  }
}
